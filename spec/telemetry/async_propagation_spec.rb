require "rails_helper"

# GH #269 step 1 spike, kept as regression specs. Each example names the claim (U1-U12 in
# docs/plans/gh-269-integrate-telemetry-dashboard.md) it depends on.
#
# Several examples run the same query once per Async child on purpose (that is what is being traced), so the N+1
# gate is off for them.
RSpec.describe "OpenTelemetry across Async fibers", prosopite: false do # rubocop:disable RSpec/DescribeClass
  let(:tracer) { otel_tracer }

  # Opens a span, runs a query and optionally fans out again: the shape of an action and of EmailsFetcher.
  def traced_work(label, nested: [])
    tracer.in_span("work #{label}") do
      Orchestration::Pipeline.where(name: "needle-#{label}").to_a
      Async::Helpers.with_semaphore(items: nested) { |inner| tracer.in_span("nested #{inner}") { inner } } if nested.any?
      label
    end
  end

  describe "Async::Helpers" do
    # U2/U3: OpenTelemetry::Context lives in a fiber-local ivar (Fiber#opentelemetry_context in api 1.12), which
    # Async children do not inherit (the `traces` backend, U3, carries it across).
    it "parents spans made in with_semaphore children under the caller's span" do
      tracer.in_span("parent") { Async::Helpers.with_semaphore(items: [ 1, 2, 3 ]) { |i| traced_work(i) } }

      parent = otel_span_named("parent")
      children = otel_spans.select { |span| span.name.start_with?("work ") }
      expect(children.size).to eq(3)
      expect(children.map(&:parent_span_id).uniq).to eq([ parent.span_id ])
      expect(children.map(&:trace_id).uniq).to eq([ parent.trace_id ])
    end

    it "parents spans made in with_barrier children under the caller's span" do
      tracer.in_span("parent") { Async::Helpers.with_barrier(items: [ 1, 2, 3 ]) { |i| traced_work(i) } }

      parent = otel_span_named("parent")
      children = otel_spans.select { |span| span.name.start_with?("work ") }
      expect(children.size).to eq(3)
      expect(children.map(&:parent_span_id).uniq).to eq([ parent.span_id ])
    end

    it "keeps one trace through the nested semaphore, as in EmailsFetcher" do
      tracer.in_span("parent") { Async::Helpers.with_semaphore(items: [ "a", "b" ]) { |i| traced_work(i, nested: [ 1, 2 ]) } }

      parent = otel_span_named("parent")
      nested = otel_spans.select { |span| span.name.start_with?("nested ") }
      expect(nested.size).to eq(4)
      expect(nested.map(&:trace_id).uniq).to eq([ parent.trace_id ])
      expect(nested.map { |span| otel_ancestors(span).map(&:name) }).to all(satisfy { |names| names.first.start_with?("work ") && names.last == "parent" })
    end

    it "leaves the caller's context untouched after the children finish" do
      tracer.in_span("parent") do |span|
        Async::Helpers.with_semaphore(items: [ 1, 2 ]) { |i| traced_work(i) }

        expect(OpenTelemetry::Trace.current_span).to equal(span)
      end
    end
  end

  describe "a PipelineRunner with a test executor" do
    # A real run (no doubles for the runner, repositories or Async); only the service registry gets one extra
    # executor, which opens a span, runs a query and fans out like EmailsFetcher.
    let(:pipeline) { create(:orchestration_pipeline) }
    let(:step)     { create(:orchestration_step, pipeline:, position: 1) }
    let(:run)      { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

    before do
      spec = self
      # Action validates agent_class against a constant, hence stub_const before the registry.
      executor = stub_const("SpikeExecutor", Class.new do
        include Orchestration::Executable

        define_singleton_method(:call) do |**|
          spec.traced_work("action", nested: [ 1, 2 ])
          { "done" => true }
        end
      end)
      stub_const("Orchestration::ServiceRegistry::REGISTRY",
                 Orchestration::ServiceRegistry::REGISTRY.merge("SpikeExecutor" => executor).freeze)
      3.times do |i|
        action = create(:orchestration_action, :service_kind, agent_class: "SpikeExecutor")
        create(:orchestration_step_action, step:, action:, position: i + 1)
      end
    end

    def run_in_job_span
      tracer.in_span("PipelineRunJob") { Orchestration::PipelineRunner.new(run).run }
      expect(run.reload.status).to eq("completed")
    end

    # Item 1.
    it "puts every parallel action span, and its nested fan-out, in the job's trace", :aggregate_failures do
      run_in_job_span

      job = otel_span_named("PipelineRunJob")
      workflow = otel_spans.find { |span| span.name.start_with?("invoke_workflow") }
      step_span = otel_spans.find { |span| span.name.start_with?("ruby_llm.workflow_step") }
      actions = otel_spans_named("work action")
      expect([ workflow.parent_span_id, step_span.parent_span_id ]).to eq([ job.span_id, workflow.span_id ])
      expect(actions.size).to eq(3)
      expect(actions.map(&:parent_span_id).uniq).to eq([ step_span.span_id ])
      expect(otel_spans_named("nested 1").size + otel_spans_named("nested 2").size).to eq(6)
      expect(otel_spans.map(&:trace_id).uniq).to eq([ job.trace_id ])
    end

    # Item 2. U1/U5: Telemetry::SqlSpans makes a SQL span per statement, without the statement text. The attribute
    # key is not checked; any "db."-prefixed one counts.
    it "gives each query a SQL span under its action span, without the literal value" do
      run_in_job_span

      sql_spans = otel_spans.select { |span| span.attributes.to_h.keys.any? { |key| key.start_with?("db.") } }
      needle_spans = sql_spans.select { |span| otel_ancestors(span).any? { |parent| parent.name == "work action" } }
      expect(needle_spans).not_to be_empty
      expect(otel_ancestors(needle_spans.first).map(&:name)).to include("work action", "PipelineRunJob")
      expect(sql_spans.map { |span| otel_span_text(span) }.join).not_to include("needle-")
    end
  end

  describe "RubyLLM and HTTP spans" do
    let(:chat_body) do
      { id: "c1", object: "chat.completion", model: "gpt-4o-mini",
        choices: [ { index: 0, message: { role: "assistant", content: "hi" }, finish_reason: "stop" } ],
        usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } }.to_json
    end

    before do
      stub_request(:post, "https://api.openai.com/v1/chat/completions")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: chat_body)
    end

    def ask_in_children
      tracer.in_span("action") do
        Async::Helpers.with_semaphore(items: [ 1, 2 ]) do
          RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("hello")
        end
      end
    end

    # Item 3, first half: RubyLLM::OpenTelemetry (ruby_llm 2.2.3) chat spans, made in Async children.
    it "nests chat spans under the action span" do
      ask_in_children

      chats = otel_spans.select { |span| span.name.start_with?("chat") }
      expect(chats.size).to eq(2)
      expect(chats.map(&:parent_span_id).uniq).to eq([ otel_span_named("action").span_id ])
    end

    # Item 3, second half. U4: the Faraday instrumentation gives a client span per request; its attribute names
    # (http.method vs http.request.method) differ by version, so any "http."-prefixed key counts.
    it "nests the HTTP client span under the chat span, with no API key in it" do
      ask_in_children

      http = otel_spans.select { |span| span.attributes.to_h.keys.any? { |key| key.start_with?("http.") } }
      expect(http.size).to eq(2)
      expect(http.map { |span| otel_ancestors(span).map(&:name) }).to all(include("action"))
      expect(http.map { |span| otel_span_text(span) }.join).not_to include("test-key")
    end
  end

  # The Faraday tracer sits inside RubyLLM's retry middleware (ruby_llm 2.2.3 transport/connection.rb), so each
  # attempt is its own client span under the one chat span. The default 0.1s retry interval keeps this fast.
  describe "an LLM call retried after a 429" do
    let(:url)  { "https://api.openai.com/v1/chat/completions" }
    let(:json) { { "Content-Type" => "application/json" } }
    let(:ok_body) do
      { id: "c1", object: "chat.completion", model: "gpt-4o-mini",
        choices: [ { index: 0, message: { role: "assistant", content: "hi" }, finish_reason: "stop" } ],
        usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } }.to_json
    end

    before do
      stub_request(:post, url).to_return(
        { status: 429, headers: json, body: { error: { message: "slow down", type: "rate_limit" } }.to_json },
        { status: 200, headers: json, body: ok_body }
      )
    end

    it "makes one HTTP client span per attempt, all children of one chat span in one trace", :aggregate_failures do
      RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("hello")

      chats = otel_spans.select { |span| span.name.start_with?("chat") }
      http = otel_spans.select { |span| span.kind == :client && span.attributes.to_h.keys.any? { |key| key.start_with?("http.") } }
      expect(a_request(:post, url)).to have_been_made.twice
      expect(chats.size).to eq(1)
      expect(http.size).to eq(2)
      expect(http.map(&:parent_span_id).uniq).to eq([ chats.first.span_id ])
      expect(http.map(&:trace_id) + chats.map(&:trace_id)).to all(eq(chats.first.trace_id))
    end
  end

  describe "request and job spans", type: :request do
    before do
      stub_const("SpikeProbeJob", Class.new(ApplicationJob) do
        def perform(_token, options)
          raise ActiveRecord::StatementInvalid, "SELECT * FROM emails WHERE body = 'secret'" if options[:fail]
        end
      end)
    end

    # Item 4, U6: Active Job spans record no arguments by default.
    it "records no job arguments on the job span" do
      SpikeProbeJob.perform_now("secret-token", { fail: false })

      job_spans = otel_spans.select { |span| span.name.include?("SpikeProbeJob") }
      expect(job_spans).not_to be_empty
      expect(job_spans.map { |span| otel_span_text(span) }.join).not_to include("secret-token")
    end

    # Item 4a, U12: exception messages (the StatementInvalid message carries SQL literals) stay out of the spans.
    it "leaves a StatementInvalid message out of every span event and attribute" do
      expect { SpikeProbeJob.perform_now("token", { fail: true }) }.to raise_error(ActiveRecord::StatementInvalid)

      expect(otel_spans.map { |span| otel_span_text(span) }.join).not_to include("secret")
      expect(otel_spans.select { |span| span.name.include?("SpikeProbeJob") }).not_to be_empty
    end

    # Item 4, U7: Rack/ActionPack spans leave the query string out.
    it "records no query string on the request span" do
      get oauth_callback_settings_email_connectors_path, params: { q: "secret-query" }

      request_span = otel_spans.find { |span| span.kind == :server }
      expect(request_span).to be_present
      expect(otel_spans.map { |span| otel_span_text(span) }.join).not_to include("secret-query")
    end
  end

  # Item 5. The real middleware and around_perform (step 4) do not exist yet, so a subscriber made here stands in
  # for Telemetry::NPlusOneReporter. This proves the span is still current when Prosopite finishes inside it; that
  # the request and job spans wrap the step 4 scan is DEFERRED to step 4 (spec/lib/telemetry/n_plus_one_scan_spec.rb).
  describe "Prosopite's n_plus_one_queries.prosopite" do
    around do |example|
      Prosopite.raise = false # spec/support/prosopite.rb sets it to true for every example
      example.run
    ensure
      Prosopite.raise = true
    end

    before { create_list(:orchestration_step, 3) }

    def scan_n_plus_one(context)
      Prosopite.scan(context)
      Orchestration::Step.find_each(&:pipeline)
      Prosopite.finish
    end

    def with_event_subscriber
      callback = lambda do |_name, _start, _finish, _id, payload|
        OpenTelemetry::Trace.current_span.add_event("prosopite.n_plus_one", attributes: { "context" => payload[:context].to_s })
      end
      ActiveSupport::Notifications.subscribed(callback, "n_plus_one_queries.prosopite") { yield }
    end

    it "lands as an event on the span that is current when the scan finishes" do
      with_event_subscriber { tracer.in_span("request") { scan_n_plus_one("GET /steps") } }

      events = otel_span_named("request").events.to_a
      expect(events.map(&:name)).to eq([ "prosopite.n_plus_one" ])
      expect(events.first.attributes).to include("context" => "GET /steps")
    end

    # Item 5a: Falcon runs request tasks as sibling fibers on one thread; each keeps its own scan and span context.
    # A request fiber: its own span and scan, yielding to the other fiber mid-scan. Only A runs an N+1.
    def request_fiber(name, seen)
      tracer.in_span("request #{name}") do |span|
        seen[name] = { scan_before: Prosopite.scan? }
        Prosopite.scan(name)
        Async::Task.current.yield
        name == "A" ? Orchestration::Step.find_each(&:pipeline) : Orchestration::Step.first&.pipeline
        seen[name][:current] = OpenTelemetry::Trace.current_span.equal?(span)
        Prosopite.finish
      end
    end

    it "keeps two concurrent fibers' scans and span contexts apart", :aggregate_failures do
      seen = {}
      with_event_subscriber do
        Sync { |root| %w[A B].map { |name| root.async { request_fiber(name, seen) } }.each(&:wait) }
      end

      expect(seen.values.pluck(:scan_before)).to eq([ false, false ])
      expect(seen.values.pluck(:current)).to eq([ true, true ])
      expect(otel_span_named("request A").events.size).to eq(1)
      expect(otel_span_named("request B").events.to_a).to be_empty
    end
  end
end

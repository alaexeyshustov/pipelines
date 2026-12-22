require "rails_helper"
require "open3"
require "socket"

# GH #269 step 3: what config/initializers/opentelemetry.rb must do (and never do). Claims U1-U12 are in
# docs/plans/gh-269-integrate-telemetry-dashboard.md.
RSpec.describe "OpenTelemetry configuration", prosopite: false do # rubocop:disable RSpec/DescribeClass
  let(:tracer) { otel_tracer }

  def span_texts(spans = otel_spans)
    spans.map { |span| otel_span_text(span) }.join("\n")
  end

  def db_spans
    otel_spans.select { |span| span.attributes.to_h.keys.any? { |key| key.start_with?("db.") } }
  end

  # Each example boots the app in a child process (the initializer runs at boot, ~2.4 s each), so every boot asserts
  # as much as it can.
  describe "the exporter wiring, per environment" do
    let(:probe_script) do
      <<~RUBY
        provider = OpenTelemetry.tracer_provider
        processors = provider.instance_variable_get(:@span_processors).map { |processor| processor.class.name }
        puts "PROBE provider=\#{provider.class}"
        puts "PROBE processors=\#{processors.join(',')}"
        puts "PROBE service=\#{provider.resource.attribute_enumerator.to_h['service.name']}"
        puts "PROBE exporter_env=\#{ENV['OTEL_TRACES_EXPORTER']}"
        provider.define_singleton_method(:shutdown) { |**args| puts "PROBE shutdown=called"; super(**args) }
        if Rails.env.test?
          provider.tracer("probe").in_span("probe") { }
          provider.force_flush
        end
      RUBY
    end

    def boot(rails_env, extra = {})
      env = { "RAILS_ENV" => rails_env, "OTEL_EXPORTER_OTLP_ENDPOINT" => nil, "OTEL_SERVICE_NAME" => nil,
              "OTEL_TRACES_EXPORTER" => nil }.merge(extra)
      out, err, status = Open3.capture3(env, Rails.root.join("bin/rails").to_s, "runner", probe_script, chdir: Rails.root.to_s)
      raise "boot failed: #{err}" unless status.success?

      # RubyLLM may log to stdout at boot (eager load under CI), so parse only the prefixed probe lines.
      out.lines.grep(/\APROBE /).to_h { |line| line.delete_prefix("PROBE ").chomp.split("=", 2) }
    end

    it "adds no processor in development without the endpoint, and names the service pipelines", :aggregate_failures do
      result = boot("development")

      expect(result["provider"]).to eq("OpenTelemetry::SDK::Trace::TracerProvider")
      expect(result["processors"]).to eq("")
      expect(result["service"]).to eq("pipelines")
    end

    it "adds no processor in development when the endpoint is blank" do
      expect(boot("development", "OTEL_EXPORTER_OTLP_ENDPOINT" => "")["processors"]).to eq("")
    end

    # U9: OTEL_TRACES_EXPORTER=none keeps the SDK from building the OTLP exporter itself; the initializer adds it by hand.
    it "adds the batch OTLP processor in development when the endpoint is set, takes the service name from the " \
       "environment and flushes at exit", :aggregate_failures do
      result = boot("development", "OTEL_EXPORTER_OTLP_ENDPOINT" => "http://127.0.0.1:9", "OTEL_SERVICE_NAME" => "pipelines-staging")

      expect(result["processors"]).to eq("OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor")
      expect(result["exporter_env"]).to eq("none")
      expect(result["service"]).to eq("pipelines-staging")
      expect(result["shutdown"]).to eq("called")
    end

    # A socket we own is the "collector": nothing may connect to it from the test env.
    it "sends nothing in the test env, even with the endpoint set and OTEL_TRACES_EXPORTER=otlp", :aggregate_failures do
      collector = TCPServer.new("127.0.0.1", 0)
      result = boot("test", "OTEL_EXPORTER_OTLP_ENDPOINT" => "http://127.0.0.1:#{collector.addr[1]}", "OTEL_TRACES_EXPORTER" => "otlp")

      expect(result["provider"]).to eq("OpenTelemetry::SDK::Trace::TracerProvider") # configured, not the no-op proxy
      expect(result["processors"]).to eq("")
      expect(result["exporter_env"]).to eq("none")
      expect { collector.accept_nonblock }.to raise_error(IO::WaitReadable) # nobody connected
    ensure
      collector&.close
    end
  end

  describe "what spans never carry", type: :request do
    before do
      stub_const("ConfigProbeJob", Class.new(ApplicationJob) do
        def perform(_token, options)
          raise ActiveRecord::StatementInvalid, "SELECT * FROM emails WHERE body = 'secret'" if options[:fail]
        end
      end)
    end

    def job_spans
      otel_spans.select { |span| span.name.include?("ConfigProbeJob") }
    end

    # U12: exception messages are dropped or redacted (SDK Span#record_exception, instrumentation settings).
    it "leaves a StatementInvalid message out of span events and attributes" do
      expect { ConfigProbeJob.perform_now("token", { fail: true }) }.to raise_error(ActiveRecord::StatementInvalid)

      expect(job_spans).not_to be_empty
      expect(span_texts).not_to include("secret")
    end

    # U6: Active Job instrumentation records no arguments.
    it "has no argument values on a job span" do
      ConfigProbeJob.perform_now("secret-token", { fail: false, note: "secret-note" })

      expect(job_spans).not_to be_empty
      expect(span_texts(job_spans)).not_to include("secret")
    end

    # U7: the OAuth authorization code is in the query string. The span exists (kind :server) but has no secret.
    it "leaves the OAuth callback code out of the request span" do
      get oauth_callback_settings_email_connectors_path, params: { code: "secret", state: "unknown" }

      expect(otel_spans.any? { |span| span.kind == :server }).to be(true)
      expect(span_texts).not_to include("secret")
    end

    # The health check is polled by load balancers; it makes no server span, while other routes still do.
    it "does not trace /up" do
      otel_exporter.reset # the request helper's login made spans already
      get rails_health_check_path

      expect(otel_spans.select { |span| span.kind == :server }).to be_empty
    end

    it "still traces other routes" do
      otel_exporter.reset
      get oauth_callback_settings_email_connectors_path

      expect(otel_spans.select { |span| span.kind == :server }).not_to be_empty
    end

    # U1/U5: a SQL span exists on SQLite, and neither a bound value nor a raw literal is in it.
    it "has no literals in SQL spans" do
      Orchestration::Pipeline.where(name: "secret@example.com").to_a
      ActiveRecord::Base.connection.select_value("SELECT 'secret-literal'")

      expect(db_spans).not_to be_empty
      expect(span_texts(db_spans)).not_to include("secret")
    end
  end

  # U1/U4: SQL and chat spans are created inside parallel actions. The executor makes a real RubyLLM call against a
  # WebMock stub.
  describe "a PipelineRunJob trace" do
    let(:chat_body) do
      { id: "c1", object: "chat.completion", model: "gpt-4o-mini",
        choices: [ { index: 0, message: { role: "assistant", content: "hi" }, finish_reason: "stop" } ],
        usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } }.to_json
    end
    let(:pipeline) { create(:orchestration_pipeline, name: "Traced") }
    let(:step)     { create(:orchestration_step, pipeline:, name: "classify", position: 1) }
    let(:run)      { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

    before do
      executor = stub_const("ConfigTraceExecutor", Class.new do
        include Orchestration::Executable

        def self.call(**)
          Orchestration::Pipeline.where(name: "needle").to_a
          RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("hello")
          { "done" => true }
        end
      end)
      stub_const("Orchestration::ServiceRegistry::REGISTRY",
                 Orchestration::ServiceRegistry::REGISTRY.merge("ConfigTraceExecutor" => executor).freeze)
      stub_request(:post, "https://api.openai.com/v1/chat/completions")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: chat_body)
      2.times do |i|
        action = create(:orchestration_action, :service_kind, agent_class: "ConfigTraceExecutor")
        create(:orchestration_step_action, step:, action:, position: i + 1)
      end
    end

    def ancestor_ids(span)
      otel_ancestors(span).map(&:span_id)
    end

    it "nests the workflow and the step under the job span" do
      PipelineRunJob.perform_now(run.id)

      job      = otel_spans.find { |span| span.name.include?("PipelineRunJob") }
      workflow = otel_span_named("invoke_workflow Pipeline Traced")
      step_span = otel_span_named("ruby_llm.workflow_step classify")
      expect([ job, workflow, step_span ]).to all(be_present)
      expect([ workflow.parent_span_id, step_span.parent_span_id ]).to eq([ job.span_id, workflow.span_id ])
    end

    it "puts each parallel action's chat and SQL spans under the step, in one trace", :aggregate_failures do
      PipelineRunJob.perform_now(run.id)

      step_span = otel_span_named("ruby_llm.workflow_step classify")
      chats = otel_spans.select { |span| span.name.start_with?("chat") }
      expect(chats.size).to eq(2) # one per parallel action
      expect(chats.map { |span| ancestor_ids(span) }).to all(include(step_span&.span_id))
      expect(db_spans.map { |span| ancestor_ids(span) }).to include(a_collection_including(step_span&.span_id))
      expect(otel_spans.map(&:trace_id).uniq.size).to eq(1)
    end
  end
end

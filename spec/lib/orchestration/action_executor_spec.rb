require "rails_helper"

RSpec.describe Orchestration::ActionExecutor do
  subject(:executor) do
    described_class.new(action_run: action_run, pipeline_run: pipeline_run, prompt_resolver: resolver)
  end

  let(:pipeline)     { create(:orchestration_pipeline) }
  let(:pipeline_run) { create(:orchestration_pipeline_run, pipeline: pipeline, status: "running") }
  let(:action_run)   { create(:orchestration_action_run, pipeline_run: pipeline_run, status: "pending") }
  let(:resolver) do
    stub_const("FakePromptResolver", Class.new do
      def call(agent_class) = { "Agent::A" => "system prompt A" }[agent_class]
    end)
    FakePromptResolver.new
  end

  describe "#prompt_for" do
    it "delegates prompt resolution to the injected resolver, passing the agent name through" do
      expect(executor.send(:prompt_for, "Agent::A")).to eq("system prompt A")
    end

    it "returns nil when the resolver resolves no prompt for the agent" do
      expect(executor.send(:prompt_for, "Agent::Missing")).to be_nil
    end
  end

  describe "#call with an agent that has message-scoped email tools" do
    let(:agent)  { create(:orchestration_agent, name: "Emails::ClassifyAgent", model: "mistral-large-latest", tools: [ "Emails::GetTool" ]) }
    let(:action) { create(:orchestration_action, kind: :agent, agent: agent) }
    let(:step_action) { create(:orchestration_step_action, action: action) }
    let(:action_run) do
      create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: step_action, status: "pending", input: { "emails" => [] })
    end

    before do
      stub_request(:post, "https://api.mistral.ai/v1/chat/completions").to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: {
          id: "chatcmpl-1", object: "chat.completion", model: "mistral-large-latest",
          choices: [ { index: 0, message: { role: "assistant", content: "done" }, finish_reason: "stop" } ],
          usage: { prompt_tokens: 10, completion_tokens: 2, total_tokens: 12 }
        }.to_json
      )
    end

    it "stores the tool class names in the agent snapshot, not tool instances" do
      executor.call

      expect(action_run.reload.agent_snapshot["tools"]).to eq([ "Emails::GetTool" ])
    end
  end

  describe "#call" do
    let(:reply_class) { Struct.new(:content) }
    let(:fake_agent_class) do
      stub_const("FakeRuntimeAgent", Class.new do
        attr_reader :chat, :questions

        def initialize(chat:, reply:)
          @chat = chat
          @reply = reply
          @questions = []
        end

        def ask(json)
          @questions << json
          @reply.call
        end
      end)
    end
    let(:fake_builder_class) do
      Struct.new(:agent, :policy) do
        def build = agent
      end
    end
    let(:chat)           { create(:chat) }
    let(:agent_content)  { "done" }
    let(:reply)          { -> { reply_class.new(agent_content) } }
    let(:runtime_agent)  { fake_agent_class.new(chat:, reply:) }
    let(:agent_attributes) { { name: "Agent::A", model: "mistral-small", prompt: "agent prompt", tools: [ "Records::TempFileTool" ] } }
    let(:agent_record)   { create(:orchestration_agent, **agent_attributes) }
    let(:action)         { create(:orchestration_action, kind: :agent, agent: agent_record) }
    let(:input)          { { "emails" => [ "a" ] } }
    let(:action_run) do
      create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: create(:orchestration_step_action, action: action),
                                        status: "pending", input: input, error: "stale", error_details: { "stale" => true })
    end
    let(:builders) { [] }
    let(:output_schema) { { "type" => "object", "required" => [ "result" ], "properties" => { "result" => { "type" => "array" } } } }
    let(:input_schema) { { "type" => "object", "required" => [ "emails" ], "properties" => { "emails" => { "type" => "array" } } } }

    before do
      allow(Orchestration::RuntimeAgentBuilder).to receive(:new) do |policy:|
        fake_builder_class.new(runtime_agent, policy).tap { |builder| builders << builder }
      end
    end

    context "with an agent action and no output schema" do
      it "completes the run, wraps the reply and clears stale errors" do
        executor.call

        expect(action_run.reload).to have_attributes(
          status: "completed", output: { "result" => "done" }, error: nil, error_details: nil,
          started_at: be_present, finished_at: be_present
        )
      end

      it "asks the agent with the run input as JSON" do
        executor.call

        expect(runtime_agent.questions).to eq([ input.to_json ])
      end

      it "persists the chat id and the resolved agent snapshot" do
        executor.call

        expect(action_run.reload).to have_attributes(
          chat_id: chat.id,
          agent_snapshot: { "model" => "mistral-small", "prompt" => "system prompt A",
                            "tools" => [ "Records::TempFileTool" ], "output_schema" => nil }
        )
      end

      it "resolves the policy from the agent record and the injected prompt resolver" do
        executor.call

        expect(builders.sole.policy).to have_attributes(model: "mistral-small", prompt: "system prompt A",
                                                        tools: [ Records::TempFileTool ], output_schema: nil)
      end
    end

    context "when the agent is asked" do
      let(:states_while_asked) { [] }
      let(:reply) do
        lambda do
          states_while_asked << action_run.reload.slice(:status, :started_at, :finished_at)
          reply_class.new("done")
        end
      end

      it "has already marked the run as running" do
        executor.call

        expect(states_while_asked.sole).to include("status" => "running", "started_at" => be_present, "finished_at" => nil)
      end
    end

    context "when the pipeline sets a model" do
      let(:pipeline) { create(:orchestration_pipeline, model: "mistral-large-latest") }

      it "uses the pipeline model over the agent model" do
        executor.call

        expect(builders.sole.policy.model).to eq("mistral-large-latest")
      end
    end

    context "when the resolver has no prompt for the agent" do
      let(:agent_attributes) { { name: "Agent::B", prompt: "agent prompt" } }

      it "falls back to the agent prompt and stores empty tools" do
        executor.call

        expect(action_run.reload.agent_snapshot).to include("prompt" => "agent prompt", "tools" => [])
      end
    end

    context "when the run has no input" do
      let(:input) { nil }

      it "asks the agent with an empty JSON object" do
        executor.call

        expect(runtime_agent.questions).to eq([ "{}" ])
      end
    end

    context "when the agent has no chat" do
      let(:runtime_agent) do
        Struct.new(:id, :reply_content) { def ask(_json) = Struct.new(:content).new(reply_content) }.new(chat.id, "done")
      end

      it "stores the agent id as the chat id" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "completed", chat_id: chat.id)
      end
    end

    context "when the agent chat is nil" do
      let(:chat) { nil }

      it "stores a nil chat id" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "completed", chat_id: nil)
      end
    end

    context "when the agent replies with a Hash and no output schema" do
      let(:agent_content) { { key: "value" } }

      it "wraps the parsed hash" do
        executor.call

        expect(action_run.reload.output).to eq({ "result" => { "key" => "value" } })
      end
    end

    context "when the agent record has nil tools" do
      let(:agent_attributes) { { name: "Agent::A", tools: nil } }

      it "snapshots an empty tool list" do
        executor.call

        expect(action_run.reload.agent_snapshot["tools"]).to eq([])
      end
    end

    context "when the agent replies with a JSON object string and no output schema" do
      let(:agent_content) { '{"x":1}' }

      it "wraps the parsed object, not the raw string" do
        executor.call

        expect(action_run.reload.output).to eq({ "result" => { "x" => 1 } })
      end
    end

    context "when the agent replies with non-string, non-hash content and no output schema" do
      let(:agent_content) { [ 1, 2 ] }

      it "wraps nil" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "completed", output: { "result" => nil })
      end
    end

    context "when the reply is not JSON but an output schema is expected" do
      let(:agent_attributes) { { name: "Agent::A", output_schema: } }
      let(:agent_content) { "plain words" }

      it "fails on parsing, before schema validation" do
        executor.call

        expect(action_run.reload).to have_attributes(
          status: "failed", error: a_string_starting_with("Invalid model output: "),
          error_details: a_hash_including("raw_response_excerpt" => "plain words")
        )
      end
    end

    context "when the agent replies with nil content and no output schema" do
      let(:agent_content) { nil }

      it "wraps nil" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "completed", output: { "result" => nil })
      end
    end

    context "when the reply matches the output schema" do
      let(:agent_attributes) { { name: "Agent::A", output_schema: } }
      let(:agent_content) { '{"result":[1]}' }

      it "stores the parsed output unwrapped and snapshots the schema" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "completed", output: { "result" => [ 1 ] })
        expect(action_run.agent_snapshot["output_schema"]).to eq(output_schema)
      end
    end

    context "when the reply violates the output schema" do
      let(:agent_attributes) { { name: "Agent::A", output_schema: } }
      let(:agent_content) { '{"result":"nope"}' }

      it "fails with invalid model output diagnostics carrying the raw reply" do
        executor.call

        expect(action_run.reload).to have_attributes(
          status: "failed", error: a_string_matching(/must be an array/), finished_at: be_present,
          error_details: a_hash_including("category" => "invalid_model_output", "raw_response_excerpt" => '{"result":"nope"}')
        )
      end
    end

    context "when policy resolution yields nothing" do
      before do
        allow(Orchestration::AgentResolutionPolicy).to receive(:new).and_return(Struct.new(:resolve).new(nil))
      end

      it "fails without building an agent" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "failed", error: "policy missing for agent action")
        expect(builders).to be_empty
      end
    end

    context "when the input satisfies the input schema" do
      let(:agent_attributes) { { name: "Agent::A", input_schema: } }

      it "runs the agent" do
        executor.call

        expect(action_run.reload.status).to eq("completed")
      end
    end

    context "when the input violates the input schema" do
      let(:agent_attributes) { { name: "Agent::A", input_schema: } }
      let(:input) { { "other" => 1 } }

      it "fails before asking the agent" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "failed", error: a_string_matching(/emails/), error_details: nil)
        expect(runtime_agent.questions).to be_empty
      end
    end

    context "when the run has no input but the input schema requires a field" do
      let(:agent_attributes) { { name: "Agent::A", input_schema: } }
      let(:input) { nil }

      it "validates an empty object" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "failed", error: a_string_matching(/emails/))
      end
    end

    context "with a service action" do
      let(:service) { Orchestration::Executors::EmailsFetcher }
      let(:action)  { create(:orchestration_action, :service_kind, agent_class: service.name) }
      let(:input)   { { "limit" => 3 } }

      before do
        service.input_schema # warm the cache before stubbing
        allow(service).to receive_messages(input_schema: nil, call: { "emails" => [] })
      end

      it "calls the service with symbolized keywords and stores its output" do
        executor.call

        expect(service).to have_received(:call).with(limit: 3)
        expect(action_run.reload).to have_attributes(status: "completed", output: { "emails" => [] },
                                                     agent_snapshot: nil, chat_id: nil, error: nil, error_details: nil)
        expect(builders).to be_empty
      end
    end

    context "when the service class is not registered" do
      let(:action) do
        create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher").tap do |service_action|
          service_action.update_column(:agent_class, "Orchestration::Executors::Missing")
        end
      end

      it "fails with the missing class name" do
        executor.call

        expect(action_run.reload).to have_attributes(
          status: "failed", error: "Service class not found: Orchestration::Executors::Missing"
        )
      end
    end

    context "when the agent raises a plain error" do
      let(:reply) { -> { raise "agent exploded" } }

      before { allow(Rails.logger).to receive(:error) }

      it "fails the run without details and does not log" do
        executor.call

        expect(action_run.reload).to have_attributes(status: "failed", error: "agent exploded", error_details: nil,
                                                     output: nil, finished_at: be_present)
        expect(Rails.logger).not_to have_received(:error)
      end
    end

    context "when the provider returns an HTTP error" do
      let(:agent_attributes) { { name: "Agent::A", model: "gpt-4.1-mini" } }
      let(:response) do
        Faraday::Response.new(status: 429, body: { "error" => { "message" => "Rate limit exceeded" } }.to_json)
      end
      let(:reply) { -> { raise RubyLLM::Error.new("An unknown error occurred", response: response) } }
      let(:summary) { "openai API error (429): Rate limit exceeded" }

      before { allow(Rails.logger).to receive(:error) }

      it "stores the structured failure" do
        executor.call

        expect(action_run.reload).to have_attributes(
          status: "failed", error: summary, finished_at: be_present,
          error_details: a_hash_including("category" => "provider_http_error", "status_code" => 429)
        )
      end

      it "logs every failure field" do
        executor.call

        expect(Rails.logger).to have_received(:error).with(satisfy { |payload|
          JSON.parse(payload) == {
            "event" => "orchestration.action_run_failed", "category" => "provider_http_error", "provider" => "openai",
            "model" => "gpt-4.1-mini", "status_code" => 429, "action_run_id" => action_run.id,
            "pipeline_run_id" => pipeline_run.id, "chat_id" => chat.id, "summary" => summary
          }
        })
      end
    end
  end
end

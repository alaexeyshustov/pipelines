require 'rails_helper'

RSpec.describe Orchestration::PipelineRunner do
  let(:pipeline_attributes) { {} }
  let(:step_attributes)     { {} }
  let(:agent_attributes)    { {} }
  let(:run_attributes)      { {} }
  let(:pipeline)     { create(:orchestration_pipeline, **pipeline_attributes) }
  let(:step1)        { create(:orchestration_step, pipeline: pipeline, name: "extract", position: 1, **step_attributes) }
  let(:action)       { create(:orchestration_action, agent: create(:orchestration_agent, name: "Orchestration::Agents::EmailsClassifier", **agent_attributes)) }
  let(:pipeline_run) { create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending", **run_attributes) }
  let(:stub_agent)   { RubyLLM::Agent.allocate }

  def build_message(content)
    msg = RubyLLM::Message.allocate
    msg.instance_variable_set(:@content, content)
    msg
  end

  before do
    allow(RubyLLM::Agent).to receive(:new).and_return(stub_agent)
    allow(stub_agent).to receive_messages(ask: build_message("classification result"), chat: create(:chat))
  end

  describe '#run' do
    context 'with a single step and one action' do
      before { create(:orchestration_step_action, step: step1, action: action, position: 1) }

      it 'transitions PipelineRun from pending to completed' do
        expect { described_class.new(pipeline_run).run }
          .to change { pipeline_run.reload.status }.from("pending").to("completed")
      end

      it 'creates an ActionRun for the step action' do
        expect { described_class.new(pipeline_run).run }
          .to change(Orchestration::ActionRun, :count).by(1)
      end

      it 'marks the ActionRun completed with output from the agent' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => "classification result" })
      end

      it 'stores the chat_id on the ActionRun after building the agent' do
        chat = create(:chat)
        allow(stub_agent).to receive(:chat).and_return(chat)
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.chat_id).to eq(chat.id)
      end

      it 'records started_at on the PipelineRun' do
        expect { described_class.new(pipeline_run).run }
          .to change { pipeline_run.reload.started_at }.from(nil)
      end
    end

    context 'when the pipeline has a model set' do
      let(:pipeline_attributes) { { model: 'mistral-large-latest' } }
      let(:agent_attributes) { { model: 'openai-gpt4' } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:with_model).and_return(stub_agent)
      end

      it 'applies the pipeline model, overriding the action model' do
        described_class.new(pipeline_run).run
        expect(stub_agent).to have_received(:with_model).with('mistral-large-latest', provider: nil, assume_model_exists: false)
      end
    end

    context 'when the pipeline has no model but the action does' do
      let(:agent_attributes) { { model: 'openai-gpt4' } }
      let(:pipeline_attributes) { { model: nil } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:with_model).and_return(stub_agent)
      end

      it 'falls back to the action model' do
        described_class.new(pipeline_run).run
        expect(stub_agent).to have_received(:with_model).with('openai-gpt4', provider: nil, assume_model_exists: false)
      end
    end

    context 'when both pipeline and action have no model' do
      let(:pipeline_attributes) { { model: nil } }
      let(:agent_attributes) { { model: nil } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:with_model)
      end

      it 'does not call with_model on the agent' do
        described_class.new(pipeline_run).run
        expect(stub_agent).not_to have_received(:with_model)
      end
    end

    context 'with a serialized orchestration agent configuration' do
      let(:serialized_chat) { create(:chat) }
      let(:serialized_agent) do
        ag = RubyLLM::Agent.allocate
        allow(ag).to receive(:chat).and_return(serialized_chat)
        ag
      end

      let(:agent_attributes) do
        {
          name: "Reusable email classifier",
          model: "mistral-small",
          tools: [ "Records::TempFileTool" ],
          prompt: "Classify incoming emails",
          output_schema: {
            "type" => "object",
            "required" => [ "result" ],
            "properties" => {
              "result" => {
                "type" => "array",
                "items" => {
                  "type" => "object",
                  "required" => [ "id" ],
                  "properties" => {
                    "id" => { "type" => "string" }
                  }
                }
              }
            }
          }
        }
      end

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(RubyLLM::Agent).to receive(:new).and_return(serialized_agent)
        allow(serialized_chat).to receive(:with_instructions)
        allow(serialized_agent).to receive_messages(
          with_model: serialized_agent,
          with_tools: serialized_agent,
          with_schema: serialized_agent,
          ask: build_message({ "result" => [ { "id" => "mail-1" } ] })
        )
      end

      it 'executes without relying on a Ruby agent subclass' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last

        expect(RubyLLM::Agent).to have_received(:new)
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => [ { "id" => "mail-1" } ] })
      end

      it 'calls the agent with the resolved input as JSON' do
        described_class.new(pipeline_run).run

        expect(serialized_agent).to have_received(:ask)
          .with(satisfy { |json| JSON.parse(json) == {} })
      end

      it 'uses the database output schema for structured output requests' do
        described_class.new(pipeline_run).run

        expect(serialized_agent).to have_received(:with_schema).with(agent_attributes[:output_schema])
      end
    end

    context 'with agent snapshot persistence' do
      let(:agent_record) do
        action.agent.tap do |a|
          a.update!(
            name: "Reusable email classifier",
            model: "mistral-small",
            tools: [ "Records::TempFileTool" ],
            prompt: "Classify incoming emails"
          )
        end
      end
      let(:snapshot_chat) { create(:chat) }
      let(:snapshot_agent) do
        ag = RubyLLM::Agent.allocate
        allow(ag).to receive(:chat).and_return(snapshot_chat)
        ag
      end

      before do
        agent_record
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(RubyLLM::Agent).to receive(:new).and_return(snapshot_agent)
        allow(snapshot_agent).to receive_messages(
          with_model: snapshot_agent, with_tools: snapshot_agent,
          with_schema: snapshot_agent,
          ask: build_message("result")
        )
        allow(snapshot_chat).to receive(:with_instructions)
      end

      it 'persists a resolved agent_snapshot on the action_run without params' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last

        expect(action_run.agent_snapshot).to include(
          "model" => "mistral-small",
          "prompt" => "Classify incoming emails",
          "tools" => [ "Records::TempFileTool" ]
        )
        expect(action_run.agent_snapshot).not_to have_key("params")
      end

      it 'persists model, prompt, tools, and output_schema in the snapshot' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last

        expect(action_run.agent_snapshot.keys).to contain_exactly("model", "prompt", "tools", "output_schema")
      end

      it 'stores tool class names as strings in the snapshot' do
        described_class.new(pipeline_run).run
        expect(Orchestration::ActionRun.last.agent_snapshot["tools"]).to all(be_a(String))
      end

      it 'does not mutate historical snapshots when the agent is later edited' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        original_snapshot = action_run.agent_snapshot.dup

        agent_record.update!(model: "mistral-large", prompt: "Updated prompt")
        action_run.reload

        expect(action_run.agent_snapshot).to eq(original_snapshot)
      end
    end

    context 'when the built agent has a chat' do
      let(:stubbed_chat) { create(:chat) }

      before do
        allow(stub_agent).to receive(:chat).and_return(stubbed_chat)
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'uses chat.id as the chat_id' do
        described_class.new(pipeline_run).run
        expect(Orchestration::ActionRun.last.chat_id).to eq(stubbed_chat.id)
      end
    end

    context 'when an Evaluation::Prompt exists for the agent class' do
      let(:chat) { instance_spy(Chat, id: nil) }

      before do
        allow(stub_agent).to receive(:chat).and_return(chat)
        Evaluation::Prompt.create!(
          name: "Orchestration::Agents::EmailsClassifier",
          system_prompt: "Custom Leva prompt for classifier",
          active: true,
          activated_at: Time.current,
          user_prompt: "{{input}}"
        )
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'applies the Evaluation::Prompt system_prompt as instructions' do
        described_class.new(pipeline_run).run
        expect(chat).to have_received(:with_instructions).with("#{Orchestration::RuntimeAgentBuilder::UNTRUSTED_INPUT_PREAMBLE}\n\nCustom Leva prompt for classifier")
      end
    end

    context 'when an Evaluation::Prompt exists for the agent' do
      let(:chat) { instance_spy(Chat, id: nil) }

      let(:agent_attributes) { { prompt: "Agent-level prompt" } }

      before do
        allow(stub_agent).to receive(:chat).and_return(chat)
        Evaluation::Prompt.create!(
          name: "Orchestration::Agents::EmailsClassifier",
          system_prompt: "Leva wins over agent prompt",
          active: true,
          activated_at: Time.current,
          user_prompt: "{{input}}"
        )
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'prefers the Evaluation::Prompt over the agent prompt' do
        described_class.new(pipeline_run).run
        expect(chat).to have_received(:with_instructions).with("#{Orchestration::RuntimeAgentBuilder::UNTRUSTED_INPUT_PREAMBLE}\n\nLeva wins over agent prompt")
      end
    end

    context 'when no Evaluation::Prompt exists but the agent has a prompt' do
      let(:chat) { instance_spy(Chat, id: nil) }

      let(:agent_attributes) { { prompt: "Agent-level fallback prompt" } }

      before do
        allow(stub_agent).to receive(:chat).and_return(chat)
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'falls back to the agent prompt' do
        described_class.new(pipeline_run).run
        expect(chat).to have_received(:with_instructions).with("#{Orchestration::RuntimeAgentBuilder::UNTRUSTED_INPUT_PREAMBLE}\n\nAgent-level fallback prompt")
      end
    end

    context 'when no Evaluation::Prompt and no agent prompt' do
      let(:chat) { instance_spy(Chat, id: nil) }

      let(:agent_attributes) { { prompt: nil } }

      before do
        allow(stub_agent).to receive(:chat).and_return(chat)
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'applies only the untrusted-input preamble as instructions' do
        described_class.new(pipeline_run).run
        expect(chat).to have_received(:with_instructions).with(Orchestration::RuntimeAgentBuilder::UNTRUSTED_INPUT_PREAMBLE)
      end
    end

    context 'with an executable action' do
      before do
        Orchestration::Executors::EmailsFetcher.input_schema # warm cache before stub is set up
        executable_action = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        create(:orchestration_step_action, step: step1, action: executable_action, position: 1)
        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "emails" => [] })
      end

      it 'calls the executable and stores its Hash output' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "emails" => [] })
      end

      it 'does not persist an agent_snapshot for service-backed runs' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.agent_snapshot).to be_nil
      end
    end

    context 'when an action raises' do
      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:ask).and_raise(RuntimeError, "agent exploded")
      end

      it 'marks the PipelineRun as failed with the error message' do
        described_class.new(pipeline_run).run
        pipeline_run.reload
        expect(pipeline_run.status).to eq("failed")
        expect(pipeline_run.error).to eq("agent exploded")
        expect(pipeline_run.finished_at).not_to be_nil
      end

      it 'marks the ActionRun as failed with the error message' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("failed")
        expect(action_run.error).to eq("agent exploded")
        expect(action_run.error_details).to be_nil
      end
    end

    context 'when the action has an input_schema and resolved input is missing a required field' do
      let(:agent_attributes) do
        { input_schema: { "type" => "object", "properties" => { "emails" => { "type" => "array" } }, "required" => [ "emails" ] } }
      end

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'marks the action_run as failed with a schema validation error' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("failed")
        expect(action_run.error).to include('emails')
      end

      it 'marks the pipeline_run as failed' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("failed")
      end
    end

    context "when the provider returns a low-signal HTTP error" do
      let(:response) do
        Faraday::Response.new(
          status: 429,
          body: {
            "error" => {
              "message" => "Rate limit exceeded",
              "type" => "rate_limit"
            }
          }.to_json
        )
      end

      let(:agent_attributes) { { model: "gpt-4.1-mini" } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(Rails.logger).to receive(:error)
        allow(stub_agent).to receive(:with_model).and_return(stub_agent)
        allow(stub_agent).to receive(:ask).and_raise(RubyLLM::Error.new("An unknown error occurred", response: response))
      end

      it "persists structured provider diagnostics on the action run" do
        described_class.new(pipeline_run).run

        expect(Orchestration::ActionRun.last).to have_attributes(
          status: "failed", error: "openai API error (429): Rate limit exceeded",
          error_details: a_hash_including("category" => "provider_http_error", "provider" => "openai", "model" => "gpt-4.1-mini",
                                          "status_code" => 429, "message" => "Rate limit exceeded")
        )
      end

      it "fails the pipeline run with the summary and logs the category" do
        described_class.new(pipeline_run).run

        expect(pipeline_run.reload.error).to eq("openai API error (429): Rate limit exceeded")
        expect(Rails.logger).to have_received(:error).with(include('"category":"provider_http_error"'))
      end

      it 'includes the failure summary in the logged JSON' do
        described_class.new(pipeline_run).run
        expect(Rails.logger).to have_received(:error).with(
          include('"summary":"openai API error (429): Rate limit exceeded"')
        )
      end

      it 'includes chat_id in the logged JSON' do
        described_class.new(pipeline_run).run
        expect(Rails.logger).to have_received(:error).with(include('"chat_id"'))
      end

      it 'logs every failure field mapped to the correct value' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last

        expect(Rails.logger).to have_received(:error).with(satisfy { |payload| JSON.parse(payload) == logged_failure(action_run) })
      end

      def logged_failure(action_run)
        {
          "event" => "orchestration.action_run_failed", "category" => "provider_http_error", "provider" => "openai",
          "model" => "gpt-4.1-mini", "status_code" => 429, "action_run_id" => action_run.id,
          "pipeline_run_id" => pipeline_run.id, "chat_id" => action_run.chat_id,
          "summary" => "openai API error (429): Rate limit exceeded"
        }
      end
    end

    context "when the provider call hits a transport timeout" do
      let(:agent_attributes) { { model: "mistral-small-latest" } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:with_model).and_return(stub_agent)
        allow(stub_agent).to receive(:ask).and_raise(RubyLLM::ConnectionError.new("execution expired"))
      end

      it "persists transport diagnostics" do
        described_class.new(pipeline_run).run

        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("failed")
        expect(action_run.error).to eq("mistral transport error: execution expired")
        expect(action_run.error_details).to include(
          "category" => "transport_error",
          "provider" => "mistral",
          "model" => "mistral-small-latest",
          "message" => "execution expired"
        )
      end
    end

    context 'when a step is disabled' do
      let(:step_attributes) { { enabled: false } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
      end

      it 'skips the disabled step and completes the pipeline' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("completed")
      end

      it 'creates no ActionRuns for the disabled step' do
        expect { described_class.new(pipeline_run).run }
          .not_to change(Orchestration::ActionRun, :count)
      end
    end

    context 'when a disabled step sits between two enabled steps' do
      before do
        step_disabled = create(:orchestration_step, pipeline: pipeline, name: "disabled", position: 2, enabled: false)
        step3         = create(:orchestration_step, pipeline: pipeline, name: "load", position: 3)
        action3       = create(:orchestration_action, agent: action.agent)
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        create(:orchestration_step_action, step: step_disabled, action: action, position: 1)
        create(:orchestration_step_action, step: step3, action: action3, position: 1)
        allow(stub_agent).to receive(:ask)
          .and_return(build_message("result"))
      end

      it 'completes the pipeline running only the enabled steps' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("completed")
        expect(Orchestration::ActionRun.count).to eq(2)
      end
    end

    context 'when steps are persisted in reverse position order' do
      let(:step_b) { create(:orchestration_step, pipeline: pipeline, name: "step_b", position: 2) }

      before do
        # step_b (position 2) is inserted into DB before step1 (position 1).
        # Without ORDER BY position the query would return step_b first, causing an
        # UnknownOutputKey failure because "extract_out" has not been accumulated yet.
        create(:orchestration_step_action, step: step_b, action: action, position: 1,
               input_mapping: { "x" => { "from" => "extract_out" } })
        create(:orchestration_step_action, step: step1, action: action, position: 1,
               output_key: "extract_out")
        allow(stub_agent).to receive(:ask).and_return(build_message("ok"))
      end

      it 'executes steps in ascending position order regardless of DB insertion order' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("completed")
      end
    end

    context 'when step 1 fails, step 2 is not started' do
      before do
        step2   = create(:orchestration_step, pipeline: pipeline, name: "transform", position: 2)
        action2 = create(:orchestration_action, agent: action.agent)
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        create(:orchestration_step_action, step: step2, action: action2, position: 1)
        allow(stub_agent).to receive(:ask).and_raise(RuntimeError, "step1 exploded")
      end

      it 'stops after step 1 and never creates an ActionRun for step 2' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("failed")
        expect(Orchestration::ActionRun.count).to eq(1)
      end
    end

    context 'when the agent has an output_schema and the output is a non-JSON string' do
      let(:agent_attributes) do
        {
          output_schema: { "type" => "object", "required" => [ "result" ], "properties" => { "result" => { "type" => "array" } } }
        }
      end

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        # agent returns a natural-language string — not parseable as a JSON array
        allow(stub_agent).to receive_messages(with_schema: stub_agent, ask: build_message("I need more information."))
      end

      it 'marks the ActionRun as failed with invalid model output diagnostics' do
        described_class.new(pipeline_run).run
        expect(Orchestration::ActionRun.last).to have_attributes(
          status: "failed", error: a_string_matching(/Invalid model output/),
          error_details: a_hash_including("category" => "invalid_model_output",
                                          "message" => a_string_matching(/Invalid model output/),
                                          "raw_response_excerpt" => a_string_including("I need more information."))
        )
      end

      it 'marks the PipelineRun as failed' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("failed")
      end

      it 'characterization: preserves status, summary, details, and raw_content together for a raising agent' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last

        aggregate_failures do
          expect(action_run.status).to eq("failed")
          expect(action_run.error).to include('Invalid model output')
          expect(action_run.error_details["category"]).to eq("invalid_model_output")
          expect(action_run.error_details["raw_response_excerpt"]).to eq("I need more information.")
          expect(action_run.finished_at).not_to be_nil
          expect(pipeline_run.reload.status).to eq("failed")
        end
      end
    end

    context 'when the agent returns a JSON array string and no output_schema is expected' do
      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:ask).and_return(build_message("[1,2,3]"))
      end

      it 'treats the parseable non-object as unstructured and wraps the raw string' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => "[1,2,3]" })
      end
    end

    context 'when the agent returns a JSON scalar string and no output_schema is expected' do
      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:ask).and_return(build_message("42"))
      end

      it 'treats the parseable number as unstructured and wraps the raw string' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => "42" })
      end
    end

    context 'when the agent returns a JSON array string but an output_schema is expected' do
      let(:agent_attributes) do
        {
          output_schema: { "type" => "object", "required" => [ "result" ], "properties" => { "result" => { "type" => "array" } } }
        }
      end

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive_messages(with_schema: stub_agent, ask: build_message("[1,2,3]"))
      end

      it 'rejects the non-object JSON with invalid model output diagnostics' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("failed")
        expect(action_run.error).to match(/Invalid model output.*expected JSON object/)
        expect(action_run.error_details["raw_response_excerpt"]).to include("[1,2,3]")
      end
    end

    context 'when the agent has an output_schema and the output is invalid' do
      let(:agent_attributes) do
        {
          name: "Reusable email classifier",
          output_schema: { "type" => "object", "required" => [ "result" ], "properties" => { "result" => { "type" => "array" } } }
        }
      end

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        generic_agent = RubyLLM::Agent.allocate
        allow(generic_agent).to receive(:chat).and_return(create(:chat))
        allow(RubyLLM::Agent).to receive(:new).and_return(generic_agent)
        allow(generic_agent).to receive_messages(with_schema: generic_agent, ask: build_message({ "result" => "not an array" }))
      end

      it 'marks the ActionRun as failed with a schema error from the agent record' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last

        expect(action_run.status).to eq("failed")
        expect(action_run.error).to include('must be an array')
        expect(action_run.error_details).to include("category" => "invalid_model_output")
      end
    end

    context 'when the agent has an output_schema and the output is valid JSON' do
      let(:agent_attributes) do
        {
          output_schema: { "type" => "object", "required" => [ "result" ], "properties" => { "result" => { "type" => "array" } } }
        }
      end

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive_messages(
          with_schema: stub_agent,
          ask: build_message({ "result" => [ { "id" => 1 } ] })
        )
      end

      it 'marks the ActionRun as completed with the parsed JSON result' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => [ { "id" => 1 } ] })
      end
    end

    context 'when the agent returns a Hash as content (already parsed)' do
      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive(:ask)
          .and_return(build_message({ "key" => "value" }))
      end

      it 'passes the Hash through without raising TypeError' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => { "key" => "value" } })
      end
    end

    context 'when the agent has an empty hash output_schema' do
      let(:agent_attributes) { { output_schema: {} } }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(stub_agent).to receive_messages(with_schema: stub_agent, ask: build_message('{"x":1}'))
      end

      it 'wraps output in { "result" => ... } because an empty hash is not present?' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("completed")
        expect(action_run.output).to eq({ "result" => { "x" => 1 } })
      end
    end

    context 'with two steps' do
      before do
        step2 = create(:orchestration_step, pipeline: pipeline, name: "transform", position: 2)
        action2 = create(:orchestration_action, agent: action.agent)
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        create(:orchestration_step_action, step: step2, action: action2, position: 1)
        allow(stub_agent).to receive(:ask).and_return(build_message("step output"))
      end

      it 'completes both steps and the PipelineRun' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("completed")
        expect(Orchestration::ActionRun.where(status: "completed").count).to eq(2)
      end

      it 'gives step2 an empty input when it has no input_mapping' do
        described_class.new(pipeline_run).run
        step2_action_run = Orchestration::ActionRun
          .joins(step_action: :step)
          .where(orchestration_steps: { name: "transform" }).first
        expect(step2_action_run.input).to eq({})
      end
    end

    context 'when pipeline_run has initial_input' do
      let(:run_attributes) { { initial_input: { "date" => "2026-04-03", "providers" => [ "gmail" ] } } }

      before do
        Orchestration::Executors::EmailsFetcher.input_schema # warm cache before stub is set up
        executable_action = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        create(:orchestration_step_action, step: step1, action: executable_action, position: 1)
        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "emails" => [] })
      end

      it 'gives step 1 empty input when it has no input_mapping (initial_input is not auto-merged)' do
        described_class.new(pipeline_run).run
        action_run = Orchestration::ActionRun.last
        expect(action_run.input).to eq({})
      end
    end

    context 'when pipeline_run has an empty initial_input and a step maps from _initial' do
      let(:run_attributes) { { initial_input: {} } }

      before do
        Orchestration::Executors::EmailsFetcher.input_schema # warm cache before stub is set up
        executable_action = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        create(:orchestration_step_action,
               step: step1, action: executable_action, position: 1,
               input_mapping: { "data" => { "from" => "_initial" } })
        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "emails" => [] })
      end

      it 'seeds _initial even for an empty hash so explicit mappings resolve without UnknownOutputKey' do
        described_class.new(pipeline_run).run
        expect(Orchestration::Executors::EmailsFetcher).to have_received(:call).with(data: {})
        expect(pipeline_run.reload.status).to eq("completed")
      end
    end

    context 'with three steps where step 3 needs step 1 output (accumulation)' do
      before do
        Orchestration::Executors::EmailsFetcher.input_schema         # warm cache before stub is set up
        Orchestration::Executors::Ingestion.input_schema # warm cache before stub is set up

        step2 = create(:orchestration_step, pipeline: pipeline, name: "filter",  position: 2)
        step3 = create(:orchestration_step, pipeline: pipeline, name: "ingest",  position: 3)

        filter_agent_record = create(:orchestration_agent, name: "Orchestration::Agents::RecordsNormalizer")

        fetch_action  = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        filter_action = create(:orchestration_action, agent: filter_agent_record)
        ingest_action = create(:orchestration_action, :service_kind,
                                agent_class: "Orchestration::Executors::Ingestion")

        create(:orchestration_step_action, step: step1, action: fetch_action,  position: 1)
        create(:orchestration_step_action, step: step2, action: filter_action, position: 1)
        create(:orchestration_step_action, step: step3, action: ingest_action, position: 1)

        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "emails" => [ { "id" => "e1" } ] })
        allow(Orchestration::Executors::Ingestion).to receive(:call).and_return({ "emails" => [] })
        allow(stub_agent).to receive(:ask)
          .and_return(build_message({ "results" => [ { "id" => "e1" } ] }))
      end

      it 'gives step 3 empty input when it has no input_mapping (cross-step data requires explicit mapping)' do
        described_class.new(pipeline_run).run

        ingest_run = Orchestration::ActionRun
          .joins(step_action: :step)
          .find_by(orchestration_steps: { name: "ingest" })

        expect(ingest_run.input).to eq({})
      end
    end

    context 'when output_schema is on the agent record (fix for Run #66)' do
      let(:store_schema) do
        { "type" => "object", "required" => [ "result" ], "properties" => { "result" => { "type" => "object" } } }
      end

      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent", output_schema: store_schema)
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive_messages(
          with_schema: stub_agent,
          ask: build_message({ "result" => { "rows_inserted" => 1, "ids" => [ 42 ] } })
        )
      end

      it 'calls with_schema, skips wrapping, and stores output as-is' do
        described_class.new(pipeline_run).run

        store_run = Orchestration::ActionRun.last
        expect(store_run.status).to eq("completed")
        expect(store_run.output).to eq({ "result" => { "rows_inserted" => 1, "ids" => [ 42 ] } })
        expect(stub_agent).to have_received(:with_schema).with(store_schema)
      end
    end

    context 'when schema is missing additionalProperties: false (regression: Run #67)' do
      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent",
                                    output_schema: {
                                      "type" => "object", "required" => [ "result" ],
                                      "properties" => { "result" => { "type" => "object" } }
                                    })
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive(:with_schema).and_return(stub_agent)
        allow(stub_agent).to receive(:ask)
          .and_raise(RuntimeError, "Invalid schema for response_format 'response': " \
                                   "In context=(), 'additionalProperties' is required to be supplied and to be false.")
      end

      it 'marks the action_run as failed with the Mistral schema error' do
        described_class.new(pipeline_run).run

        store_run = Orchestration::ActionRun.last
        expect(store_run.status).to eq("failed")
        expect(store_run.error).to include('additionalProperties')
      end
    end

    context 'when schema includes additionalProperties: false at all object levels (fix for Run #67)' do
      let(:store_schema) do
        {
          "type"                 => "object",
          "additionalProperties" => false,
          "required"             => [ "result" ],
          "properties"           => {
            "result" => {
              "type"                 => "object",
              "additionalProperties" => false,
              "properties"           => {
                "rows_inserted" => { "type" => "integer" },
                "ids"           => { "type" => "array" }
              }
            }
          }
        }
      end

      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent", output_schema: store_schema)
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive_messages(
          with_schema: stub_agent,
          ask: build_message({ "result" => { "rows_inserted" => 1, "ids" => [ 42 ] } })
        )
      end

      it 'calls with_schema with additionalProperties: false at all levels and completes successfully' do
        described_class.new(pipeline_run).run

        expect(stub_agent).to have_received(:with_schema).with(
          hash_including(
            "additionalProperties" => false,
            "properties"           => hash_including(
              "result" => hash_including("additionalProperties" => false)
            )
          )
        )
        expect(Orchestration::ActionRun.last.status).to eq("completed")
      end
    end

    context 'when schema has array field missing items (regression: Run #68)' do
      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent",
                                    output_schema: {
                                      "type" => "object", "additionalProperties" => false,
                                      "required" => [ "result" ],
                                      "properties" => {
                                        "result" => {
                                          "type" => "object", "additionalProperties" => false,
                                          "properties" => {
                                            "rows_inserted" => { "type" => "integer" },
                                            "ids"           => { "type" => "array" }
                                          }
                                        }
                                      }
                                    })
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive(:with_schema).and_return(stub_agent)
        allow(stub_agent).to receive(:ask)
          .and_raise(RuntimeError, "Invalid schema for response_format 'response': " \
                                   "In context=('properties', 'result', 'properties', 'ids'), array schema missing items.")
      end

      it 'marks the action_run as failed with the Mistral schema error' do
        described_class.new(pipeline_run).run

        store_run = Orchestration::ActionRun.last
        expect(store_run.status).to eq("failed")
        expect(store_run.error).to include('array schema missing items')
      end
    end

    context 'when schema includes items on all array fields (fix for Run #68)' do
      let(:store_schema) do
        {
          "type"                 => "object",
          "additionalProperties" => false,
          "required"             => [ "result" ],
          "properties"           => {
            "result" => {
              "type"                 => "object",
              "additionalProperties" => false,
              "properties"           => {
                "rows_inserted" => { "type" => "integer" },
                "ids"           => { "type" => "array", "items" => {} }
              }
            }
          }
        }
      end

      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent", output_schema: store_schema)
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive_messages(
          with_schema: stub_agent,
          ask: build_message({ "result" => { "rows_inserted" => 1, "ids" => [ 42 ] } })
        )
      end

      it 'calls with_schema with items on all arrays and completes successfully' do
        described_class.new(pipeline_run).run

        ids_schema = hash_including("items" => anything)
        expect(stub_agent).to have_received(:with_schema).with(
          hash_including(
            "properties" => hash_including(
              "result" => hash_including("properties" => hash_including("ids" => ids_schema))
            )
          )
        )
        expect(Orchestration::ActionRun.last.status).to eq("completed")
      end
    end

    context 'when schema has items without type (regression: Run #69)' do
      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent",
                                    output_schema: {
                                      "type" => "object", "additionalProperties" => false,
                                      "required" => [ "result" ],
                                      "properties" => {
                                        "result" => {
                                          "type" => "object", "additionalProperties" => false,
                                          "properties" => {
                                            "rows_inserted" => { "type" => "integer" },
                                            "ids"           => { "type" => "array", "items" => {} }
                                          }
                                        }
                                      }
                                    })
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive(:with_schema).and_return(stub_agent)
        allow(stub_agent).to receive(:ask)
          .and_raise(RuntimeError, "Invalid schema for response_format 'response': " \
                                   "In context=('properties', 'result', 'properties', 'ids', 'items'), " \
                                   "schema must have a 'type' key.")
      end

      it 'marks the action_run as failed with the Mistral schema error' do
        described_class.new(pipeline_run).run

        store_run = Orchestration::ActionRun.last
        expect(store_run.status).to eq("failed")
        expect(store_run.error).to include("schema must have a 'type' key")
      end
    end

    context 'when schema items includes a type (fix for Run #69)' do
      let(:store_schema) do
        {
          "type"                 => "object",
          "additionalProperties" => false,
          "required"             => [ "result" ],
          "properties"           => {
            "result" => {
              "type"                 => "object",
              "additionalProperties" => false,
              "properties"           => {
                "rows_inserted" => { "type" => "integer" },
                "ids"           => { "type" => "array", "items" => { "type" => "integer" } }
              }
            }
          }
        }
      end

      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent", output_schema: store_schema)
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive_messages(
          with_schema: stub_agent,
          ask: build_message({ "result" => { "rows_inserted" => 1, "ids" => [ 42 ] } })
        )
      end

      it 'calls with_schema with typed items and completes successfully' do
        described_class.new(pipeline_run).run

        ids_schema = hash_including("items" => { "type" => "integer" })
        expect(stub_agent).to have_received(:with_schema).with(
          hash_including(
            "properties" => hash_including(
              "result" => hash_including("properties" => hash_including("ids" => ids_schema))
            )
          )
        )
        expect(Orchestration::ActionRun.last.status).to eq("completed")
      end
    end

    context 'when store agent returns result as non-object (regression: Run #64)' do
      before do
        store_agent_record = create(:orchestration_agent, name: "Records::StoreAgent",
                                    output_schema: {
                                      "type" => "object", "required" => [ "result" ],
                                      "properties" => { "result" => { "type" => "object" } }
                                    })
        store_action = create(:orchestration_action, agent: store_agent_record)
        create(:orchestration_step_action, step: step1, action: store_action, position: 1)

        allow(stub_agent).to receive_messages(with_schema: stub_agent, ask: build_message({ "result" => [ 1, 2, 3 ] }))
      end

      it 'marks the store action_run as failed with a schema validation error' do
        described_class.new(pipeline_run).run

        store_run = Orchestration::ActionRun.last
        expect(store_run.status).to eq("failed")
        expect(store_run.error).to include('data.result must be an object')
      end
    end

    context 'when a step has two parallel actions with distinct output keys' do
      before do
        Orchestration::Executors::EmailsFetcher.input_schema # warm cache before stub is set up

        step2 = create(:orchestration_step, pipeline: pipeline, name: "consume", position: 2)
        fetch_a = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        fetch_b = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        consume_action = create(:orchestration_action, agent: action.agent)

        create(:orchestration_step_action, step: step1, action: fetch_a, position: 1, output_key: "source_a")
        create(:orchestration_step_action, step: step1, action: fetch_b, position: 2, output_key: "source_b")
        create(:orchestration_step_action,
               step: step2, action: consume_action, position: 1,
               input_mapping: {
                 "a" => { "from" => "source_a" },
                 "b" => { "from" => "source_b" }
               })

        allow(Orchestration::Executors::EmailsFetcher).to receive(:call)
          .and_return({ "data" => "alpha" }, { "data" => "beta" })
      end

      it 'both parallel outputs are accessible to the next step via their output_keys' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("completed")
        consume_run = Orchestration::ActionRun.joins(step_action: :step).find_by(orchestration_steps: { name: "consume" })
        expect(consume_run.input).to eq({ "a" => { "data" => "alpha" }, "b" => { "data" => "beta" } })
      end
    end

    context 'when an input_mapping references a sibling action in the same step' do
      before do
        Orchestration::Executors::EmailsFetcher.input_schema # warm cache before stub is set up

        step2 = create(:orchestration_step, pipeline: pipeline, name: "process", position: 2)
        sibling_a = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        sibling_b = create(:orchestration_action, agent: action.agent)

        create(:orchestration_step_action, step: step1, action: action, position: 1)
        create(:orchestration_step_action, step: step2, action: sibling_a, position: 1, output_key: "sib_a")
        create(:orchestration_step_action,
               step: step2, action: sibling_b, position: 2, output_key: "sib_b",
               input_mapping: { "data" => { "from" => "sib_a" } })

        allow(stub_agent).to receive(:ask).and_return(build_message("result"))
        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "result" => [] })
      end

      it 'marks the sibling-referencing action_run failed at resolve-time with UnknownOutputKey' do
        described_class.new(pipeline_run).run
        sib_b_run = Orchestration::ActionRun
          .joins(:step_action)
          .where(orchestration_step_actions: { output_key: "sib_b" })
          .first
        expect(sib_b_run.status).to eq("failed")
        expect(sib_b_run.error).to include('unknown output key: "sib_a"')
      end

      it 'does not execute the valid sibling when a resolver error marks any action_run in the step failed' do
        described_class.new(pipeline_run).run
        expect(Orchestration::Executors::EmailsFetcher).not_to have_received(:call)
      end
    end

    context 'when input_mapping references an unknown output key' do
      before do
        create(:orchestration_step_action,
               step: step1, action: action, position: 1,
               input_mapping: { "x" => { "from" => "nonexistent" } })
      end

      it 'creates the action_run and marks it failed with the resolver message' do
        described_class.new(pipeline_run).run
        expect(Orchestration::ActionRun.count).to eq(1)
        action_run = Orchestration::ActionRun.last
        expect(action_run.status).to eq("failed")
        expect(action_run.error).to eq('unknown output key: "nonexistent"')
      end

      it 'marks the pipeline_run as failed' do
        described_class.new(pipeline_run).run
        expect(pipeline_run.reload.status).to eq("failed")
      end

      it 'leaves the action_run input as {} when resolution fails before execution' do
        described_class.new(pipeline_run).run
        expect(Orchestration::ActionRun.last.input).to eq({})
      end

      it 'does not invoke the agent when all action_runs fail at input resolution' do
        described_class.new(pipeline_run).run
        expect(stub_agent).not_to have_received(:ask)
      end
    end

    context 'when input_mapping references a missing path' do
      before do
        Orchestration::Executors::EmailsFetcher.input_schema # warm cache before stub is set up

        fetch_action = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        classify_action = create(:orchestration_action, agent: action.agent)
        step2 = create(:orchestration_step, pipeline: pipeline, name: "classify", position: 2)

        create(:orchestration_step_action, step: step1, action: fetch_action, position: 1, output_key: "fetch")
        create(:orchestration_step_action,
               step: step2, action: classify_action, position: 1,
               input_mapping: { "x" => { "from" => "fetch", "path" => "nonexistent.deep" } })

        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "emails" => [] })
      end

      it 'marks the classify action_run failed with the specific MissingPath message' do
        described_class.new(pipeline_run).run
        classify_run = Orchestration::ActionRun
          .joins(step_action: :step)
          .find_by(orchestration_steps: { name: "classify" })
        expect(classify_run.status).to eq("failed")
        expect(classify_run.error).to include("nonexistent.deep")
      end
    end

    context 'when filter agent returns a bare array (regression: Run #58 TypeError)' do
      let(:run_attributes) do
        {
          initial_input: { "operations" => [
            { "type" => "filter_by_ids", "source" => "emails", "ids_from" => "result.results", "output" => "emails" },
            { "type" => "pick", "keys" => [ "emails" ] }
          ] }
        }
      end

      before do
        Orchestration::Executors::EmailsFetcher.input_schema         # warm cache before stub is set up
        Orchestration::Executors::Ingestion.input_schema # warm cache before stub is set up

        step2 = create(:orchestration_step, pipeline: pipeline, name: "filter",  position: 2)
        step3 = create(:orchestration_step, pipeline: pipeline, name: "ingest",  position: 3)

        filter_agent_record = create(:orchestration_agent, name: "Orchestration::Agents::RecordsNormalizer")

        fetch_action  = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
        filter_action = create(:orchestration_action, agent: filter_agent_record)
        ingest_action = create(:orchestration_action, :service_kind,
                                agent_class: "Orchestration::Executors::Ingestion")


        create(:orchestration_step_action, step: step1, action: fetch_action,  position: 1)
        create(:orchestration_step_action, step: step2, action: filter_action, position: 1)
        create(:orchestration_step_action, step: step3, action: ingest_action, position: 1,
               input_mapping: { "operations" => { "from" => "_initial", "path" => "operations" } })

        allow(Orchestration::Executors::EmailsFetcher).to receive(:call).and_return({ "emails" => [ { "id" => "e1" } ] })
        allow(stub_agent).to receive(:ask)
          .and_return(build_message([ { "id" => "e1" } ]))
      end

      it 'completes with empty emails instead of crashing with TypeError' do
        described_class.new(pipeline_run).run

        ingest_run = Orchestration::ActionRun
          .joins(step_action: :step)
          .find_by(orchestration_steps: { name: "ingest" })

        expect(ingest_run.status).to eq("completed")
        expect(ingest_run.output).to eq({ "emails" => [] })
      end
    end
  end

  describe 'prompt resolver injection' do
    let(:agent_name) { "Orchestration::Agents::EmailsClassifier" }

    before { create(:orchestration_step_action, step: step1, action: action, position: 1) }

    # Captures every prompt_override handed to AgentResolutionPolicy during a run,
    # so we can assert which resolved system_prompt reached the policy.
    def capture_prompt_overrides
      captured = []
      allow(Orchestration::AgentResolutionPolicy).to receive(:new).and_wrap_original do |orig, **kwargs|
        captured << kwargs[:prompt_override]
        orig.call(**kwargs)
      end
      captured
    end

    context 'when separate runs resolve against updated prompt versions' do
      let(:second_run) { create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending") }

      def run_with_resolver(run)
        overrides = capture_prompt_overrides
        described_class.new(run, prompt_resolver: Evaluation::ActivePromptResolver).run
        overrides
      end

      it 'does not pick up a newly created inactive version' do
        create(:orchestration_prompt, :active, name: agent_name, system_prompt: "prompt v1", version: 1)
        expect(run_with_resolver(pipeline_run)).to include("prompt v1")

        create(:orchestration_prompt, name: agent_name, system_prompt: "prompt v2", version: 2)
        second = run_with_resolver(second_run)

        expect(second).to include("prompt v1")
        expect(second).not_to include("prompt v2")
      end

      it 'picks up a newly activated version on a fresh run without stale caching' do
        create(:orchestration_prompt, :active, name: agent_name, system_prompt: "prompt v1", version: 1)
        expect(run_with_resolver(pipeline_run)).to include("prompt v1")

        v2 = create(:orchestration_prompt, name: agent_name, system_prompt: "prompt v2", version: 2)
        v2.activate!

        expect(run_with_resolver(second_run)).to include("prompt v2")
      end

      it 'passes no override (so the agent prompt applies) when no version is active' do
        action.agent.update!(prompt: "agent default prompt")
        create(:orchestration_prompt, name: agent_name, system_prompt: "draft only", version: 1)

        overrides = run_with_resolver(pipeline_run)

        expect(overrides).not_to include("draft only")
        expect(overrides.compact).to be_empty
      end
    end

    context 'when a resolver instance is injected via the kwarg' do
      let(:recording_resolver_class) do
        stub_const("RecordingResolver", Class.new do
          attr_reader :received

          def initialize = @received = []
          def call(agent_class) = @received.push(agent_class) && "injected prompt"
        end)
      end

      it 'uses the injected resolver and never reads the global port' do
        fake_resolver = stub_const("RecordingPromptResolver", recording_resolver_class).new
        allow(Orchestration).to receive(:prompt_resolver).and_call_original

        described_class.new(pipeline_run, prompt_resolver: fake_resolver).run

        expect(fake_resolver.received).to include(agent_name)
        expect(Orchestration).not_to have_received(:prompt_resolver)
      end
    end

    context 'when the injected resolver does not respond to #call' do
      it 'raises ArgumentError' do
        expect { described_class.new(pipeline_run, prompt_resolver: Object.new) }
          .to raise_error(ArgumentError, /prompt_resolver must respond to #call/)
      end
    end
  end

  describe 'heartbeat' do
    include ActiveSupport::Testing::TimeHelpers

    let(:service_action) { create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::DriveDocumentsSync") }
    let(:step2)          { create(:orchestration_step, pipeline: pipeline, name: "second", position: 2) }
    let(:seen)           { {} }
    let(:start)          { Time.zone.local(2026, 4, 1, 12) }

    before do
      create(:orchestration_step_action, step: step1, action: service_action, position: 1, output_key: "first")
      create(:orchestration_step_action, step: step2, action: service_action, position: 1, output_key: "second")
      travel_to(start)
    end

    after { Orchestration::Current.reset }

    # Reads the stored value (the spec's own look at the row is not the code under test).
    def stored_heartbeat = Prosopite.pause { Orchestration::PipelineRun.where(id: pipeline_run.id).pick(:heartbeat_at) }

    def stub_executor(&block)
      calls = 0
      allow(Orchestration::Executors::DriveDocumentsSync).to receive(:call) do
        calls += 1
        yield(calls)
        { "ok" => true }
      end
    end

    it 'sets heartbeat_at when the run starts' do
      stub_executor { |_call| seen[:during_first] = stored_heartbeat }

      described_class.new(pipeline_run).run

      expect(seen[:during_first]).to eq(start)
    end

    it 'touches it before and after each step' do
      stub_executor do |call|
        seen[:"during_#{call}"] = stored_heartbeat
        travel 5.minutes
      end

      described_class.new(pipeline_run).run

      expect(seen[:during_1]).to eq(start)
      expect(seen[:during_2]).to eq(start + 5.minutes) # set after step 1, before step 2
      expect(pipeline_run.reload.heartbeat_at).to eq(start + 10.minutes) # set after the last step
    end

    # Executors run in Async tasks (a new fiber each) and the app isolates CurrentAttributes per fiber
    # (config.active_support.isolation_level = :fiber), so the runner must set the run inside the task too.
    it 'makes the run the current one inside the executor, which runs in its own Async task, and clears it afterwards' do
      stub_executor { |call| seen[:"current_#{call}"] = Orchestration::Current.pipeline_run&.id }

      described_class.new(pipeline_run).run

      expect(seen).to eq(current_1: pipeline_run.id, current_2: pipeline_run.id)
      expect(Orchestration::Current.pipeline_run).to be_nil
    end

    it 'lets Heartbeat.beat inside an executor stamp the run' do
      stub_executor do |call|
        next unless call == 1

        travel 2.minutes
        Orchestration::Heartbeat.beat
        seen[:beat] = stored_heartbeat
      end

      described_class.new(pipeline_run).run

      expect(seen[:beat]).to eq(start + 2.minutes)
    end

    it 'clears the current run when a step fails' do
      allow(Orchestration::Executors::DriveDocumentsSync).to receive(:call).and_raise(RuntimeError, "boom")

      described_class.new(pipeline_run).run

      expect(pipeline_run.reload.status).to eq("failed")
      expect(Orchestration::Current.pipeline_run).to be_nil
    end

    it 'clears the current run when the runner itself raises' do
      allow(Orchestration::Executors::DriveDocumentsSync).to receive(:call).and_return({ "ok" => true })
      allow(pipeline_run).to receive(:update!).and_call_original
      allow(pipeline_run).to receive(:update!).with(hash_including(status: "completed")).and_raise(ActiveRecord::StatementInvalid, "db gone")

      expect { described_class.new(pipeline_run).run }.to raise_error(ActiveRecord::StatementInvalid)
      expect(Orchestration::Current.pipeline_run).to be_nil
    end

    it 'stamps the beat after a step that ran, even when the next step fails to resolve its input' do
      step_action = Orchestration::StepAction.find_by!(output_key: "second")
      step_action.update!(input_mapping: { "x" => { "from" => "missing" } })
      stub_executor { |_call| nil }

      described_class.new(pipeline_run).run

      expect(pipeline_run.reload).to have_attributes(status: "failed", heartbeat_at: start)
    end
  end
end

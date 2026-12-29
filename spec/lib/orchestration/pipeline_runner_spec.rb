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
        Orchestration::Executors::EmailsFetcher.input_schema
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

    # A connect or request timeout (config/initializers/ruby_llm.rb) through the real agent loop.
    context "when every attempt at the provider times out" do
      let(:agent_attributes) { { model: "mistral-small-latest" } }
      let!(:provider) { stub_request(:post, "https://api.mistral.ai/v1/chat/completions").to_timeout }

      before do
        create(:orchestration_step_action, step: step1, action: action, position: 1)
        allow(RubyLLM::Agent).to receive(:new).and_call_original
      end

      it "retries on the same model, then fails the action run as a transport error" do
        described_class.new(pipeline_run).run

        expect(provider).to have_been_requested.times(RubyLLM.config.max_retries + 1)
        expect(Orchestration::ActionRun.last).to have_attributes(
          status: "failed", error: "mistral transport error: execution expired",
          error_details: a_hash_including("category" => "transport_error", "model" => "mistral-small-latest")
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
        Orchestration::Executors::EmailsFetcher.input_schema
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
        Orchestration::Executors::EmailsFetcher.input_schema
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
        Orchestration::Executors::EmailsFetcher.input_schema
        Orchestration::Executors::Ingestion.input_schema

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
        Orchestration::Executors::EmailsFetcher.input_schema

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
        Orchestration::Executors::EmailsFetcher.input_schema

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
        Orchestration::Executors::EmailsFetcher.input_schema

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
        Orchestration::Executors::EmailsFetcher.input_schema
        Orchestration::Executors::Ingestion.input_schema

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
      expect(seen[:during_2]).to eq(start + 5.minutes)
      expect(pipeline_run.reload.heartbeat_at).to eq(start + 10.minutes)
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
      allow(pipeline_run).to receive(:owned_update).and_call_original
      allow(pipeline_run).to receive(:owned_update).with(anything, hash_including(status: "completed")).and_raise(ActiveRecord::StatementInvalid, "db gone")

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

  shared_context 'with recording service steps' do
    let(:sync)     { Orchestration::Executors::DriveDocumentsSync }
    let(:calls)    { [] }
    let(:failing)  { [] }
    let(:run_pipeline) { pipeline }

    before do
      allow(sync).to receive(:call) do |**input|
        calls << input
        raise "boom #{input[:tag]}" if failing.include?(input[:tag])

        { "tag" => input[:tag], "upstream" => input[:upstream] }
      end
    end

    def called_tags = calls.pluck(:tag)

    def add_step(position, name: "step#{position}", **attributes)
      create(:orchestration_step, pipeline: run_pipeline, name:, position:, **attributes)
    end

    def add_step_action(step, tag, mapping: {}, position: 1)
      create(:orchestration_step_action,
             step:, action: create(:orchestration_action, :service_kind, agent_class: sync.name),
             position:, output_key: "out_#{tag}",
             input_mapping: { "tag" => { "value" => tag } }.merge(mapping))
    end

    def stale_run(**attributes)
      create(:orchestration_pipeline_run, pipeline: run_pipeline, status: "running",
             started_at: 30.minutes.ago, heartbeat_at: 20.minutes.ago, **attributes)
    end

    def fresh_run(**attributes)
      create(:orchestration_pipeline_run, pipeline: run_pipeline, status: "running",
             started_at: 30.minutes.ago, heartbeat_at: 1.minute.ago, **attributes)
    end

    def seed_action_run(run, step_action, status: "completed", **attributes)
      create(:orchestration_action_run, pipeline_run: run, step_action:, status:, **attributes)
    end

    def action_run_for(run, step_action) = Orchestration::ActionRun.find_by!(pipeline_run: run, step_action:)

    def stored(run) = Orchestration::PipelineRun.find(run.id)
  end

  describe 'claim (GH #185)' do
    include_context 'with recording service steps'

    let!(:sa_first) { add_step_action(add_step(1), "s1") } # rubocop:disable RSpec/LetSetup
    let!(:sa_second) { add_step_action(add_step(2), "s2") }

    it 'exposes Busy and Superseded errors' do
      expect([ described_class::Busy, described_class::Superseded ]).to all(be < StandardError)
    end

    it 'is a no-op for a completed run: nothing created, status unchanged, no executor call' do
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed")

      expect { described_class.new(run).run }.not_to change(Orchestration::ActionRun, :count)

      expect(stored(run).status).to eq("completed")
      expect(sync).not_to have_received(:call)
    end

    it 'is a no-op for a failed run and keeps its error' do
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed", error: "earlier")

      expect { described_class.new(run).run }.not_to change(Orchestration::ActionRun, :count)

      expect(stored(run)).to have_attributes(status: "failed", error: "earlier")
      expect(sync).not_to have_received(:call)
    end

    it 'raises Busy for a running run with a fresh heartbeat and executes nothing', :aggregate_failures do
      run = fresh_run

      expect { described_class.new(run).run }.to raise_error(described_class::Busy)

      expect(sync).not_to have_received(:call)
      expect(stored(run).status).to eq("running")
      expect(Orchestration::ActionRun.count).to eq(0)
    end

    it 'claims and completes a stale running run' do
      run = stale_run

      described_class.new(run).run

      expect(stored(run)).to have_attributes(status: "completed", claim_token: be_present)
      expect(called_tags).to eq(%w[s1 s2])
    end

    it 'drops a stale running run silently (no Busy) when another blocking run of the pipeline exists', :aggregate_failures do
      run = stale_run
      other = fresh_run

      expect { described_class.new(run).run }.not_to raise_error

      expect(sync).not_to have_received(:call)
      expect(stored(run).status).to eq("running")
      expect(stored(other).status).to eq("running")
      expect(Orchestration::ActionRun.count).to eq(0)
    end

    it 'raises Busy for a second runner that arrives while the first holds the claim, executing nothing twice' do # rubocop:disable RSpec/ExampleLength
      run = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      second_outcome = nil
      allow(sync).to receive(:call) do |**input|
        calls << input
        if calls.size == 1
          begin
            described_class.new(Orchestration::PipelineRun.find(run.id)).run
          rescue described_class::Busy => e
            second_outcome = e
          end
        end
        { "tag" => input[:tag] }
      end

      described_class.new(run).run

      expect(second_outcome).to be_a(described_class::Busy)
      expect(called_tags).to eq(%w[s1 s2])
      expect(stored(run).status).to eq("completed")
    end

    it 'raises Superseded at the next step boundary when the claim token changed, without overwriting the status' do
      run = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      allow(sync).to receive(:call) do |**input|
        calls << input
        Orchestration::PipelineRun.where(id: run.id).update_all(claim_token: "someone-else", status: "running")
        { "tag" => input[:tag] }
      end

      expect { described_class.new(run).run }.to raise_error(described_class::Superseded)

      expect(called_tags).to eq(%w[s1])
      expect(stored(run)).to have_attributes(status: "running", claim_token: "someone-else")
    end

    it 'raises Superseded at the next step boundary when the run is resumed mid-run, leaving the status pending' do
      run = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      allow(sync).to receive(:call) do |**input|
        calls << input
        Orchestration::PipelineRun.where(id: run.id).update_all(heartbeat_at: 11.minutes.ago)
        Orchestration::PipelineRun.find(run.id).resume
        { "tag" => input[:tag] }
      end

      expect { described_class.new(run).run }.to raise_error(described_class::Superseded)

      expect(called_tags).to eq(%w[s1])
      expect(stored(run)).to have_attributes(status: "pending", claim_token: nil, finished_at: nil)
    end

    it 'does not write the final completed status when the token changed during the last step' do # rubocop:disable RSpec/ExampleLength
      run = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      sa_second.step.update!(enabled: false)
      allow(sync).to receive(:call) do |**input|
        Orchestration::PipelineRun.where(id: run.id).update_all(claim_token: "someone-else")
        { "tag" => input[:tag] }
      end

      begin
        described_class.new(run).run
      rescue described_class::Superseded
        nil # raising here is allowed; overwriting the status is not
      end

      expect(stored(run)).to have_attributes(status: "running", claim_token: "someone-else", finished_at: nil)
    end

    it 'does not write the failed status when the token changed before the step failed' do # rubocop:disable RSpec/ExampleLength
      run = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      allow(sync).to receive(:call) do |**|
        Orchestration::PipelineRun.where(id: run.id).update_all(claim_token: "someone-else")
        raise "boom"
      end

      begin
        described_class.new(run).run
      rescue described_class::Superseded
        nil
      end

      expect(stored(run)).to have_attributes(status: "running", error: nil)
    end
  end

  describe 'resume (GH #185)' do
    include_context 'with recording service steps'

    let(:step_one) { add_step(1) }
    let(:step_two) { add_step(2) }
    let(:initial_input) { { "q" => 1 } }

    context 'when step 1 completed and step 2 failed, via a real first run' do
      let!(:sa_first) { add_step_action(step_one, "s1") }
      let!(:sa_second) do
        add_step_action(step_two, "s2", mapping: { "upstream" => { "from" => "out_s1" }, "init" => { "from" => "_initial" } })
      end
      let(:failing) { [ "s2" ] }
      let(:first_run) { create(:orchestration_pipeline_run, pipeline:, status: "pending", initial_input:) }

      before do
        described_class.new(first_run).run
        failing.clear
        calls.clear
      end

      it 'starts out failed with step 2 failed' do
        expect(stored(first_run).status).to eq("failed")
        expect(action_run_for(first_run, sa_second).status).to eq("failed")
      end

      it 'does not call the executor for the completed step and runs the failed one' do
        expect(stored(first_run).resume).to be(true)

        described_class.new(stored(first_run)).run

        expect(called_tags).to eq(%w[s2])
        expect(stored(first_run)).to have_attributes(status: "completed", error: nil)
      end

      it 'feeds step 2 the stored output of step 1 and _initial' do
        stored(first_run).resume

        described_class.new(stored(first_run)).run

        expect(calls.first).to include(
          upstream: { "tag" => "s1", "upstream" => nil },
          init: { "q" => 1 }
        )
        expect(action_run_for(first_run, sa_second).input).to eq(
          "tag" => "s2", "upstream" => { "tag" => "s1", "upstream" => nil }, "init" => { "q" => 1 }
        )
      end

      it 'keeps the completed ActionRun untouched and resets the failed one in place' do
        done_before = action_run_for(first_run, sa_first)
        failed_before = action_run_for(first_run, sa_second)
        stored(first_run).resume

        described_class.new(stored(first_run)).run

        done_after = action_run_for(first_run, sa_first)
        expect(done_after).to have_attributes(id: done_before.id, status: "completed", output: done_before.output,
                                              started_at: done_before.started_at, finished_at: done_before.finished_at)
        expect(action_run_for(first_run, sa_second)).to have_attributes(id: failed_before.id, status: "completed", error: nil)
      end

      it 'leaves exactly one ActionRun per step action' do
        stored(first_run).resume

        described_class.new(stored(first_run)).run

        expect(Orchestration::ActionRun.where(pipeline_run: first_run).group(:step_action_id).count.values).to eq([ 1, 1 ])
      end
    end

    context 'when only some actions of a parallel step failed' do
      let!(:sa_a) { add_step_action(step_one, "a", position: 1) }
      let!(:sa_b) { add_step_action(step_one, "b", position: 2) }
      let!(:sa_c) do
        add_step_action(step_two, "c", mapping: { "a" => { "from" => "out_a" }, "b" => { "from" => "out_b" } })
      end
      let(:run) { stale_run }
      let!(:done_a) { seed_action_run(run, sa_a, output: { "tag" => "a" }, started_at: 25.minutes.ago, finished_at: 24.minutes.ago) }
      let!(:failed_b) do
        seed_action_run(run, sa_b, status: "failed", error: "boom b", finished_at: 24.minutes.ago,
                                   error_details: { "category" => "x" })
      end

      it 're-runs only the failed action' do
        described_class.new(run).run

        expect(called_tags).to eq(%w[b c])
      end

      it 'reuses the same rows, completes them and creates only the missing one', :aggregate_failures do
        expect { described_class.new(run).run }.to change(Orchestration::ActionRun, :count).from(2).to(3)

        expect(action_run_for(run, sa_a)).to have_attributes(id: done_a.id, status: "completed", output: { "tag" => "a" })
        expect(action_run_for(run, sa_b)).to have_attributes(id: failed_b.id, status: "completed", error: nil, error_details: nil)
        expect(stored(run).status).to eq("completed")
      end

      it 'hands the next step the outputs of both the kept and the re-run action' do
        described_class.new(run).run

        expect(action_run_for(run, sa_c).input).to eq(
          "tag" => "c", "a" => { "tag" => "a" }, "b" => { "tag" => "b", "upstream" => nil }
        )
      end
    end

    context 'when a parallel step failed while resolving the input mapping of one action' do
      let!(:sa_a) { add_step_action(step_one, "a", position: 1) } # rubocop:disable RSpec/LetSetup
      let!(:sa_b) do
        add_step_action(step_one, "b", position: 2, mapping: { "x" => { "from" => "nonexistent" } })
      end
      let(:first_run) { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

      before do
        described_class.new(first_run).run
        sa_b.update!(input_mapping: { "tag" => { "value" => "b" } }) # rubocop:disable App/NoUpdateInBefore
        calls.clear
      end

      it 'fails the first run without executing the sibling' do
        expect(stored(first_run).status).to eq("failed")
        expect(Orchestration::ActionRun.where(pipeline_run: first_run).pluck(:status)).to match_array(%w[pending failed])
      end

      it 'runs both actions after the mapping is fixed and the run is resumed, reusing the rows', :aggregate_failures do
        ids = Orchestration::ActionRun.where(pipeline_run: first_run).pluck(:id)

        expect(stored(first_run).resume).to be(true)
        described_class.new(stored(first_run)).run

        expect(called_tags).to match_array(%w[a b])
        expect(stored(first_run).status).to eq("completed")
        expect(Orchestration::ActionRun.where(pipeline_run: first_run).pluck(:id)).to match_array(ids)
      end
    end

    context 'when an action was left running by a dead worker' do
      let!(:sa_first) { add_step_action(step_one, "s1") }
      let(:run) { stale_run }
      let(:chat) { create(:chat) }
      let!(:orphan) do
        seed_action_run(run, sa_first, status: "running", input: { "tag" => "old" }, output: nil, started_at: 25.minutes.ago,
                                       chat_id: chat.id, agent_snapshot: { "model" => "m" }, error: "stale error",
                                       error_details: { "category" => "x" }, finished_at: 24.minutes.ago)
      end

      it 're-runs it in place' do
        described_class.new(run).run

        expect(called_tags).to eq(%w[s1])
        expect(Orchestration::ActionRun.where(pipeline_run: run).pluck(:id)).to eq([ orphan.id ])
        expect(stored(run).status).to eq("completed")
      end

      it 'clears chat, snapshot, error and error details left over from the earlier attempt' do
        described_class.new(run).run

        expect(orphan.reload).to have_attributes(
          status: "completed", chat_id: nil, agent_snapshot: nil, error: nil, error_details: nil,
          input: { "tag" => "s1" }, output: { "tag" => "s1", "upstream" => nil }
        )
        expect(orphan.started_at).to be > 5.minutes.ago
        expect(orphan.finished_at).to be > 5.minutes.ago
      end
    end

    context 'when a completed ActionRun has no output' do
      let!(:sa_first) { add_step_action(step_one, "s1") }
      let!(:sa_second) { add_step_action(step_two, "s2", mapping: { "upstream" => { "from" => "out_s1" } }) } # rubocop:disable RSpec/LetSetup
      let(:run) { stale_run }

      before { seed_action_run(run, sa_first, output: nil) }

      it 'passes {} downstream and does not re-run it' do
        described_class.new(run).run

        expect(calls).to eq([ { tag: "s2", upstream: {} } ])
      end
    end

    context 'when a step was added since the run' do
      let!(:sa_first) { add_step_action(step_one, "s1") }
      let(:run) { stale_run }

      before do
        seed_action_run(run, sa_first, output: { "tag" => "s1" })
        add_step_action(step_two, "s2", mapping: { "upstream" => { "from" => "out_s1" } })
      end

      it 'executes the new step and completes the run', :aggregate_failures do
        described_class.new(run).run

        expect(called_tags).to eq(%w[s2])
        expect(calls.first[:upstream]).to eq({ "tag" => "s1" })
        expect(stored(run).status).to eq("completed")
        expect(Orchestration::ActionRun.where(pipeline_run: run).count).to eq(2)
      end
    end

    context 'when a step was disabled since the run' do
      let!(:sa_first) { add_step_action(step_one, "s1") }
      let!(:sa_second) { add_step_action(step_two, "s2") }
      let(:step_three) { add_step(3) }
      let!(:sa_third) { add_step_action(step_three, "s3", mapping: { "x" => { "from" => "out_s2" } }) }
      let(:run) { stale_run }

      before do
        seed_action_run(run, sa_first, output: { "tag" => "s1" })
        seed_action_run(run, sa_second, output: { "tag" => "s2" })
        step_two.update!(enabled: false) # rubocop:disable App/NoUpdateInBefore
      end

      it 'skips the disabled step and does not offer its output downstream (UnknownOutputKey)' do
        described_class.new(run).run

        expect(called_tags).to be_empty
        expect(action_run_for(run, sa_third)).to have_attributes(status: "failed", error: 'unknown output key: "out_s2"')
        expect(stored(run).status).to eq("failed")
      end

      it 'leaves the disabled step\'s ActionRun alone' do
        stale = Orchestration::ActionRun.find_by!(pipeline_run: run, step_action: sa_second)
        stale.update_columns(status: "failed", error: "old")
        sa_third.update!(input_mapping: { "tag" => { "value" => "s3" } })

        described_class.new(run).run

        expect(stale.reload).to have_attributes(status: "failed", error: "old")
        expect(called_tags).to eq(%w[s3])
        expect(stored(run).status).to eq("completed")
      end
    end

    context 'when counting queries' do
      def action_run_selects(run)
        count = 0
        counter = lambda do |*, payload|
          count += 1 if payload[:sql].match?(/\ASELECT .*FROM "orchestration_action_runs"/) && payload[:name] != "SCHEMA"
        end
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.new(run).run }
        count
      end

      def seeded_run_with_completed_steps(count) # rubocop:disable Metrics/AbcSize
        local = create(:orchestration_pipeline)
        steps = (1..(count + 1)).map { |i| create(:orchestration_step, pipeline: local, name: "n#{local.id}-#{i}", position: i) }
        run = create(:orchestration_pipeline_run, pipeline: local, status: "running",
                                                    started_at: 30.minutes.ago, heartbeat_at: 20.minutes.ago)
        steps.each_with_index do |step, index|
          step_action = create(:orchestration_step_action, step:, output_key: "k#{local.id}_#{index}",
                                                           action: create(:orchestration_action, :service_kind, agent_class: sync.name))
          create(:orchestration_action_run, pipeline_run: run, step_action:, status: "completed", output: {}) if index < count
        end
        run
      end

      it 'looks up the run\'s ActionRuns the same number of times however many steps are already completed' do
        few = action_run_selects(seeded_run_with_completed_steps(1))
        many = action_run_selects(seeded_run_with_completed_steps(4))

        expect(many).to eq(few)
      end
    end
  end

  describe 'single-step runs (GH #179)' do
    include_context 'with recording service steps'

    let!(:sa_first)  { add_step_action(add_step(1), "s1") }
    let!(:sa_second) do
      add_step_action(add_step(2), "s2", mapping: { "upstream" => { "from" => "out_s1" }, "init" => { "from" => "_initial" } })
    end
    let!(:sa_third) { add_step_action(add_step(3), "s3", mapping: { "upstream" => { "from" => "out_s2" } }) }
    let(:step_two) { sa_second.step }
    let(:source_run) do
      create(:orchestration_pipeline_run, pipeline:, status: "completed", initial_input: { "q" => 1 }).tap do |run|
        seed_action_run(run, sa_first, output: { "tag" => "s1", "from" => "source" })
      end
    end
    let(:single_run) do
      create(:orchestration_pipeline_run, pipeline:, status: "pending", target_step: step_two, source_run:,
                                          initial_input: { "q" => 1 })
    end

    it 'runs only the target step and completes the run', :aggregate_failures do
      described_class.new(single_run).run

      expect(called_tags).to eq(%w[s2])
      expect(Orchestration::ActionRun.where(pipeline_run: single_run).pluck(:step_action_id)).to eq([ sa_second.id ])
      expect(stored(single_run).status).to eq("completed")
    end

    it 'feeds the target step the outputs of the source chain and the initial input' do
      described_class.new(single_run).run

      expect(calls.first).to include(upstream: { "tag" => "s1", "from" => "source" }, init: { "q" => 1 })
    end

    it 'takes the outputs of earlier runs along the whole chain' do
      middle = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step_two, source_run:)
      seed_action_run(middle, sa_second, output: { "tag" => "s2", "from" => "middle" })
      last = create(:orchestration_pipeline_run, pipeline:, status: "pending", target_step: sa_third.step, source_run: middle)

      described_class.new(last).run

      expect(calls.first).to include(upstream: { "tag" => "s2", "from" => "middle" })
    end

    it 'fails the action run when a needed output is missing, without running others', :aggregate_failures do
      run = create(:orchestration_pipeline_run, pipeline:, status: "pending", target_step: step_two)

      described_class.new(run).run

      expect(called_tags).to be_empty
      expect(stored(run).status).to eq("failed")
      expect(action_run_for(run, sa_second).error).to include("out_s1")
    end

    it 'does not change a full run', :aggregate_failures do
      full = create(:orchestration_pipeline_run, pipeline:, status: "pending", initial_input: { "q" => 1 })

      described_class.new(full).run

      expect(called_tags).to eq(%w[s1 s2 s3])
      expect(stored(full)).to have_attributes(status: "completed", target_step_id: nil)
    end

    context 'when the target step fails and the run is resumed' do
      let(:failing) { [ "s2" ] }

      it 'runs only the target step again, reusing its action run', :aggregate_failures do
        described_class.new(single_run).run
        expect(stored(single_run).status).to eq("failed")
        failing.clear
        calls.clear

        expect(stored(single_run).resume).to be(true)
        described_class.new(stored(single_run)).run

        expect(called_tags).to eq(%w[s2])
        expect(stored(single_run).status).to eq("completed")
        expect(Orchestration::ActionRun.where(pipeline_run: single_run).count).to eq(1)
      end
    end
  end

  describe 'escaping errors (GH #184)' do
    include_context 'with recording service steps'

    let!(:sa_first) { add_step_action(add_step(1), "s1") }
    let!(:sa_second) { add_step_action(add_step(2), "s2") }
    let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

    # Lets the first n beats through, then raises +error+: the run dies after step 1 with step 2's ActionRun prepared.
    def raise_on_beat(number, error)
      calls_so_far = 0
      allow(Orchestration::PipelineRunRepository).to receive(:beat).and_wrap_original do |original, *args|
        calls_so_far += 1
        raise error if calls_so_far == number

        original.call(*args)
      end
    end

    def action_statuses(pipeline_run) = Orchestration::ActionRun.where(pipeline_run:).order(:id).pluck(:status)

    it '(a) fails the run and its active ActionRuns with the error, keeps completed ones and re-raises', :aggregate_failures do
      raise_on_beat(3, RuntimeError.new("boom"))

      expect { described_class.new(run).run }.to raise_error(RuntimeError, "boom")

      expect(stored(run)).to have_attributes(status: "failed", error: "RuntimeError: boom", finished_at: be_present)
      expect(action_run_for(run, sa_first)).to have_attributes(status: "completed", error: nil)
      expect(action_run_for(run, sa_second)).to have_attributes(status: "failed", error: "RuntimeError: boom",
                                                                 finished_at: be_present)
    end

    it '(a) leaves the failed run resumable' do
      raise_on_beat(3, RuntimeError.new("boom"))

      expect { described_class.new(run).run }.to raise_error(RuntimeError)

      expect(stored(run)).to be_resumable
    end

    it '(b) records the class name when the message is blank' do
      raise_on_beat(3, RuntimeError.new(""))

      expect { described_class.new(run).run }.to raise_error(RuntimeError)

      expect(stored(run)).to have_attributes(status: "failed", error: "RuntimeError")
      expect(action_run_for(run, sa_second).error).to eq("RuntimeError")
    end

    it '(c) mutates nothing when the claim was taken over (Superseded)', :aggregate_failures do
      seed_action_run(run, sa_second, status: "running")
      allow(sync).to receive(:call) do |**input|
        Orchestration::PipelineRun.where(id: run.id).update_all(claim_token: "someone-else", status: "running")
        { "tag" => input[:tag] }
      end

      allow(Orchestration::PipelineRunRepository).to receive(:mark_failed).and_call_original

      expect { described_class.new(run).run }.to raise_error(described_class::Superseded)

      expect(Orchestration::PipelineRunRepository).not_to have_received(:mark_failed)
      expect(stored(run)).to have_attributes(status: "running", claim_token: "someone-else", error: nil, finished_at: nil)
      expect(action_statuses(run)).to contain_exactly("completed", "running")
    end

    it "(d) leaves the new owner's rows untouched when another error escapes after a takeover" do
      sa_second.step.update!(enabled: false)
      seed_action_run(run, sa_second, status: "running")
      allow(Orchestration::PipelineRunRepository).to receive(:mark_completed).and_wrap_original do |*|
        Orchestration::PipelineRun.where(id: run.id).update_all(claim_token: "someone-else")
        raise "boom"
      end

      expect { described_class.new(run).run }.to raise_error(RuntimeError, "boom")

      expect(stored(run)).to have_attributes(status: "running", claim_token: "someone-else", error: nil, finished_at: nil)
      expect(action_statuses(run)).to contain_exactly("completed", "running")
    end

    it '(e) logs a failure of the failing write as a warning and still raises the original error' do
      raise_on_beat(3, RuntimeError.new("boom"))
      allow(Orchestration::ActionRunRepository).to receive(:fail_active).and_raise(ActiveRecord::StatementInvalid, "db gone")
      allow(Rails.logger).to receive(:warn)

      expect { described_class.new(run).run }.to raise_error(RuntimeError, "boom")

      expect(Rails.logger).to have_received(:warn).with(/db gone/)
    end

    it '(e) does not leave the run failed while its ActionRuns are still active when the failing write breaks halfway' do
      raise_on_beat(3, RuntimeError.new("boom"))
      allow(Orchestration::ActionRunRepository).to receive(:fail_active).and_raise(ActiveRecord::StatementInvalid, "db gone")
      allow(Rails.logger).to receive(:warn)

      expect { described_class.new(run).run }.to raise_error(RuntimeError, "boom")

      expect(stored(run).status).to eq("running")
      expect(action_run_for(run, sa_second).status).to eq("pending")
    end

    it '(f) does not rescue Busy: the live worker keeps its run' do
      live = fresh_run
      allow(Orchestration::ActionRunRepository).to receive(:fail_active)

      expect { described_class.new(live).run }.to raise_error(described_class::Busy)

      expect(stored(live)).to have_attributes(status: "running", error: nil)
      expect(Orchestration::ActionRunRepository).not_to have_received(:fail_active)
    end

    it '(f) does not rescue a failing claim: a run nobody owns is not failed by the runner' do
      allow(Orchestration::PipelineRunRepository).to receive(:claim).and_raise(ActiveRecord::StatementInvalid, "db gone")
      allow(Orchestration::PipelineRunRepository).to receive(:mark_failed)

      expect { described_class.new(run).run }.to raise_error(ActiveRecord::StatementInvalid, /db gone/)

      expect(Orchestration::PipelineRunRepository).not_to have_received(:mark_failed)
      expect(stored(run).status).to eq("pending")
    end

    context 'when one action of a parallel step raises past its own handling while another is still running' do
      let(:other) { add_step_action(sa_first.step, "s1b", position: 2) }

      it '(g) leaves no running ActionRun behind and fails the run with the error', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        other
        never = Async::Condition.new
        allow(sync).to receive(:call) do |**input|
          raise "step failed" if input[:tag] == "s1"

          never.wait
        end
        allow(Orchestration::ActionRunRepository).to receive(:mark_failed).and_raise(ActiveRecord::StatementInvalid, "db gone")

        # The timeout turns an unstopped sibling (the reactor would wait for it forever) into a failure instead of a hang.
        expect { Timeout.timeout(5) { described_class.new(run).run } }.to raise_error(ActiveRecord::StatementInvalid, /db gone/)

        expect(stored(run)).to have_attributes(status: "failed", error: "ActiveRecord::StatementInvalid: db gone")
        expect(Orchestration::ActionRun.where(pipeline_run: run, status: "running")).to be_empty
        expect(action_statuses(run)).to all(eq("failed"))
      end
    end
  end

  # GH #269: every LLM call of a run is attributed to a RubyLLM workflow (ruby_llm_usages.workflow_id /
  # workflow_step_id) so cost can be summed per run and per step, see Orchestration::UsageWorkflow.
  describe 'usage workflow (GH #269)' do
    include_context 'with recording service steps'

    let(:step_one) { add_step(1) }
    let(:step_two) { add_step(2) }
    let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

    def stub_openai
      stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return(
        status: 200, headers: { "Content-Type" => "application/json" },
        body: { id: "c", object: "chat.completion", model: "gpt-4o-mini",
                choices: [ { index: 0, message: { role: "assistant", content: "hi" }, finish_reason: "stop" } ],
                usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }.to_json
      )
    end

    # The executor makes one real (stubbed over HTTP) chat call, as an agent action does.
    def ask_in_executor
      allow(sync).to receive(:call) do |**input|
        calls << input
        raise "boom #{input[:tag]}" if failing.include?(input[:tag])

        RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("hello")
        { "tag" => input[:tag] }
      end
    end

    def rows = RubyLLM::ActiveRecord::Usage.order(:id)

    before do
      stub_openai
      ask_in_executor
    end

    context 'with two parallel actions in one step' do
      before do
        add_step_action(step_one, "a", position: 1)
        add_step_action(step_one, "b", position: 2)
      end

      it 'stamps both usage rows with the run workflow and the step id', :aggregate_failures do
        described_class.new(run).run

        expect(rows.count).to eq(2)
        expect(rows.pluck(:workflow_id, :workflow_step_id)).to all(eq([ "pipeline-run-#{run.id}", "step-#{step_one.id}" ]))
      end

      it 'names the workflow after the pipeline and the step after the step' do
        described_class.new(run).run

        expect(rows.pluck(:workflow_name, :workflow_step_name)).to all(eq([ "Pipeline #{pipeline.name}", step_one.name ]))
      end
    end

    context 'with two steps' do
      before do
        add_step_action(step_one, "s1")
        add_step_action(step_two, "s2")
      end

      it 'gives each step its own step id inside the one workflow' do
        described_class.new(run).run

        expect(rows.pluck(:workflow_id, :workflow_step_id)).to eq(
          [ [ "pipeline-run-#{run.id}", "step-#{step_one.id}" ], [ "pipeline-run-#{run.id}", "step-#{step_two.id}" ] ]
        )
      end

      it 'gives a second run of the pipeline its own workflow id and the same step ids', :aggregate_failures do
        described_class.new(run).run
        other = create(:orchestration_pipeline_run, pipeline:, status: "pending")
        described_class.new(other).run

        expect(rows.pluck(:workflow_id).uniq).to eq([ "pipeline-run-#{run.id}", "pipeline-run-#{other.id}" ])
        expect(rows.pluck(:workflow_step_id).uniq).to eq([ "step-#{step_one.id}", "step-#{step_two.id}" ])
      end

      it 'does not leak the workflow into LLM calls made after the run' do
        described_class.new(run).run
        RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("later")

        expect(rows.last).to have_attributes(workflow_id: nil, workflow_step_id: nil)
      end

      it 'passes Superseded through unchanged and keeps the rows written before it', :aggregate_failures do
        allow(sync).to receive(:call) do |**input|
          calls << input
          RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("hello")
          Orchestration::PipelineRun.where(id: run.id).update_all(claim_token: "someone-else", status: "running")
          { "tag" => input[:tag] }
        end

        expect { described_class.new(run).run }
          .to raise_error(described_class::Superseded, "pipeline run #{run.id} was taken over")

        expect(stored(run)).to have_attributes(status: "running", claim_token: "someone-else", error: nil)
        expect(rows.pluck(:workflow_id)).to eq([ "pipeline-run-#{run.id}" ])
      end

      it 'passes Busy through unchanged and writes no usage', :aggregate_failures do
        busy_run = fresh_run

        expect { described_class.new(busy_run).run }
          .to raise_error(described_class::Busy, "pipeline run #{busy_run.id} is being processed")

        expect(rows).to be_empty
      end
    end

    context 'when a failed run is resumed' do
      let(:failing) { [ "s2" ] }
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

      before do
        add_step_action(step_one, "s1")
        add_step_action(step_two, "s2")
      end

      it 'keeps one workflow id across attempts, and each step its own id', :aggregate_failures do
        described_class.new(run).run
        failing.clear
        expect(stored(run).resume).to be(true)

        described_class.new(stored(run)).run

        expect(rows.pluck(:workflow_id).uniq).to eq([ "pipeline-run-#{run.id}" ])
        expect(rows.pluck(:workflow_step_id)).to eq([ "step-#{step_one.id}", "step-#{step_two.id}" ])
      end
    end

    context 'with a single-step run' do
      before do
        add_step_action(step_one, "s1")
        add_step_action(step_two, "s2")
      end

      it 'is its own workflow, carrying only the target step' do
        single = create(:orchestration_pipeline_run, pipeline:, status: "pending", target_step: step_two)

        described_class.new(single).run

        expect(rows.pluck(:workflow_id, :workflow_step_id)).to eq([ [ "pipeline-run-#{single.id}", "step-#{step_two.id}" ] ])
      end
    end
  end
end

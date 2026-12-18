require "rails_helper"

RSpec.describe Evaluation::Sampler do
  let(:orchestration_agent) do
    create(:orchestration_agent,
           name: "Emails::ClassifyAgent",
           model: "mistral-large-latest",
           tools: [ "Records::TempFileTool" ],
           output_schema: {
             "type" => "object",
             "properties" => {
               "results" => {
                 "type" => "array",
                 "items" => {
                   "type" => "object",
                   "properties" => {
                     "id"   => { "type" => "string" },
                     "tags" => { "type" => "array", "items" => { "type" => "string" } }
                   }
                 }
               }
             }
           })
  end

  let(:step_action) do
    action = create(:orchestration_action, kind: :agent, agent: orchestration_agent)
    create(:orchestration_step_action, action: action)
  end

  let(:classify_prompt) { create(:orchestration_prompt, name: "Emails::ClassifyAgent") }
  let(:experiment) { create(:evaluation_experiment, prompt: classify_prompt) }
  let(:dataset_sample) do
    create(:evaluation_dataset_sample,
           dataset: experiment.dataset,
           input: { "emails" => [ { "id" => "1", "subject" => "Job offer" } ] })
  end

  let(:final_output) { '{"results":[{"id":"1","tags":["job"]}]}' }

  let(:mistral_tool_call_response) do
    {
      id: "chatcmpl-1", object: "chat.completion", model: "mistral-large-latest",
      choices: [ {
        index: 0,
        message: {
          role: "assistant", content: nil,
          tool_calls: [ { id: "call_abc", type: "function",
                          function: { name: "temp_file",
                                      arguments: { action: "write", filename: "output.txt", content: "data" }.to_json } } ]
        },
        finish_reason: "tool_calls"
      } ],
      usage: { prompt_tokens: 100, completion_tokens: 20, total_tokens: 120 }
    }
  end

  let(:mistral_final_response) do
    {
      id: "chatcmpl-2", object: "chat.completion", model: "mistral-large-latest",
      choices: [ {
        index: 0,
        message: { role: "assistant", content: final_output },
        finish_reason: "stop"
      } ],
      usage: { prompt_tokens: 150, completion_tokens: 30, total_tokens: 180 }
    }
  end

  before do
    orchestration_agent
    step_action
    stub_request(:post, "https://api.mistral.ai/v1/chat/completions")
      .to_return(
        { status: 200, body: mistral_tool_call_response.to_json, headers: { "Content-Type" => "application/json" } }
      ).then.to_return(
        { status: 200, body: mistral_final_response.to_json, headers: { "Content-Type" => "application/json" } }
      )
  end

  describe ".call" do
    subject(:sample) do
      described_class.call(experiment: experiment, dataset_sample: dataset_sample, prompt: experiment.prompt).sample
    end

    it "creates and returns a Sample record" do
      expect { sample }.to change(Evaluation::Sample, :count).by(1)
    end

    it "returns the persisted Sample" do
      expect(sample).to be_a(Evaluation::Sample)
    end

    it "links the sample to the experiment and dataset_sample" do
      expect(sample.experiment).to eq(experiment)
      expect(sample.dataset_sample).to eq(dataset_sample)
    end

    it "captures the tool call trace" do
      expect(sample.tool_calls).to be_an(Array)
      expect(sample.tool_calls.first).to include("tool_name" => "temp_file")
    end

    it "blocks write tools and records the sentinel result in the trace" do
      expect(sample.tool_calls.first["result"]).to eq("[write tool blocked during sampling]")
    end

    it "captures the final agent output" do
      expect(sample.output).to eq(final_output)
    end

    it "stores the agent's non-cached input and output tokens summed over both calls" do
      expect(sample).to have_attributes(input_tokens: 250, output_tokens: 50)
    end

    it "stores the trial duration as non-negative integer milliseconds" do
      expect(sample.duration_ms).to be_an(Integer).and be >= 0
    end

    it "stores the agent cost as a BigDecimal when the model has registry pricing" do
      expect(sample.cost).to be_a(BigDecimal).and be > 0
    end

    # A dropped connection is retried by RubyLLM and recorded as a failed usage entry with no tokens (cost nil),
    # which makes Trial#task_cost.total nil. (A plain HTTP 500 is recorded with zero tokens, so it does not.)
    context "when a provider attempt failed before the call that succeeded" do
      let(:json) { { "Content-Type" => "application/json" } }

      before do
        stub_request(:post, "https://api.mistral.ai/v1/chat/completions")
          .to_raise(Faraday::ConnectionFailed.new("connection dropped after the request was sent"))
          .then.to_return({ status: 200, body: mistral_tool_call_response.to_json, headers: json })
          .then.to_return({ status: 200, body: mistral_final_response.to_json, headers: json })
      end

      it "prices only the succeeded attempts, so the failed one does not nil the cost" do
        expected = BigDecimal("0")
        price = RubyLLM.models.find("mistral-large-latest").pricing.text_tokens.standard
        [ [ 100, 20 ], [ 150, 30 ] ].each do |input, output|
          expected += ((BigDecimal(input.to_s) * BigDecimal(price.input_per_million.to_s)) +
                       (BigDecimal(output.to_s) * BigDecimal(price.output_per_million.to_s))) / 1_000_000
        end

        expect(sample).to have_attributes(input_tokens: 250, output_tokens: 50)
        expect(sample.cost).to be_a(BigDecimal).and eq(expected)
      end
    end

    context "when the sample model has no known price (Ollama)" do
      let(:experiment) do
        create(:evaluation_experiment, prompt: classify_prompt, sample_model: "ollama/qwen3")
      end

      before do
        stub_request(:post, "#{RubyLLM.config.ollama_api_base}/chat/completions").to_return(
          status: 200, headers: { "Content-Type" => "application/json" },
          body: { id: "chatcmpl-3", object: "chat.completion", model: "qwen3",
                  choices: [ { index: 0, message: { role: "assistant", content: final_output }, finish_reason: "stop" } ],
                  usage: { prompt_tokens: 40, completion_tokens: 8, total_tokens: 48 } }.to_json
        )
      end

      it "stores nil cost but keeps tokens and duration" do
        expect(sample).to have_attributes(cost: nil, input_tokens: 40, output_tokens: 8)
        expect(sample.duration_ms).to be_an(Integer)
      end
    end

    # Emails::ClassifyTool asks a separate classifier chat from inside execute. The evaluation runner counts every
    # usage event raised during the task (task_tokens, duration), so the stored cost must cover that call too.
    context "when a tool makes its own LLM request on a separate chat" do
      let(:json) { { "Content-Type" => "application/json" } }
      let(:orchestration_agent) do
        create(:orchestration_agent, name: "Emails::ClassifyAgent", model: "mistral-large-latest",
                                     tools: [ "Emails::ClassifyTool" ])
      end
      let(:classify_tool_call_response) do
        mistral_tool_call_response.deep_merge(
          choices: [ { message: { tool_calls: [ { id: "call_abc", type: "function",
                                                  function: { name: "classify_emails",
                                                              arguments: { emails: [ { id: "1", subject: "Job offer" } ] }.to_json } } ] } } ]
        )
      end
      let(:nested_response) do
        { id: "chatcmpl-nested", object: "chat.completion", model: "mistral-large-latest",
          choices: [ { index: 0, message: { role: "assistant", content: final_output }, finish_reason: "stop" } ],
          usage: { prompt_tokens: 70, completion_tokens: 9, total_tokens: 79 } }
      end

      def call_cost(input, output)
        price = RubyLLM.models.find("mistral-large-latest").pricing.text_tokens.standard
        rates = [ price.input_per_million, price.output_per_million ].map { |rate| BigDecimal(rate.to_s) }
        ((input * rates.first) + (output * rates.last)) / 1_000_000
      end

      before do
        stub_request(:post, "https://api.mistral.ai/v1/chat/completions").to_return(
          { status: 200, body: classify_tool_call_response.to_json, headers: json },
          { status: 200, body: nested_response.to_json, headers: json },
          { status: 200, body: mistral_final_response.to_json, headers: json }
        )
      end

      it "stores a cost covering the outer agent's calls and the nested call, matching the stored tokens" do
        expect(sample).to have_attributes(input_tokens: 100 + 70 + 150, output_tokens: 20 + 9 + 30)
        expect(sample.cost).to eq(call_cost(100, 20) + call_cost(70, 9) + call_cost(150, 30))
      end

      # EmailsClassifier fixes its model when the class loads, so a Setting change in the example would come too late.
      def use_ollama_classifier
        stub_const("OllamaClassifier", Class.new(Orchestration::Agents::EmailsClassifier))
        LlmModels.ref("ollama/qwen3").declare_on(OllamaClassifier)
        stub_const("Orchestration::ToolResolver::REGISTRY",
                   Orchestration::ToolResolver::REGISTRY.merge(
                     "Emails::ClassifyTool" => Emails::ClassifyTool.with_classifier(OllamaClassifier)
                   ).freeze)
        stub_request(:post, "https://api.mistral.ai/v1/chat/completions").to_return(
          { status: 200, body: classify_tool_call_response.to_json, headers: json },
          { status: 200, body: mistral_final_response.to_json, headers: json }
        )
      end

      it "stores nil cost when the nested call runs on an unpriced model, since part of the cost is unknown" do
        use_ollama_classifier
        ollama = stub_request(:post, "#{RubyLLM.config.ollama_api_base}/chat/completions")
                 .to_return(status: 200, headers: json, body: nested_response.merge(model: "qwen3").to_json)

        expect(sample.cost).to be_nil
        expect(ollama).to have_been_requested
      end
    end

    it "logs blocked write tool calls" do
      allow(Rails.logger).to receive(:info)
      sample
      expect(Rails.logger).to have_received(:info).with(include("temp_file").and(include("blocked")))
    end

    context "when experiment has a sample_model" do
      let(:experiment) do
        create(:evaluation_experiment,
               prompt: classify_prompt,
               sample_model: "mistral-small-latest")
      end

      it "passes sample_model to AgentResolutionPolicy" do
        allow(Orchestration::AgentResolutionPolicy).to receive(:new).and_call_original
        sample
        expect(Orchestration::AgentResolutionPolicy).to have_received(:new)
          .with(hash_including(pipeline_model: "mistral-small-latest"))
      end
    end

    context "when a prompt with a system_prompt override is given" do
      let(:evaluation_prompt) do
        create(:orchestration_prompt,
               name: "Emails::ClassifyAgent",
               system_prompt: "Custom evaluation instructions.")
      end

      it "passes the system_prompt as prompt_override to AgentResolutionPolicy" do
        allow(Orchestration::AgentResolutionPolicy).to receive(:new).and_call_original
        described_class.call(experiment: experiment, dataset_sample: dataset_sample, prompt: evaluation_prompt)
        expect(Orchestration::AgentResolutionPolicy).to have_received(:new)
          .with(hash_including(prompt_override: "Custom evaluation instructions."))
      end
    end

    context "when the agent tool is read-only" do
      let(:orchestration_agent) do
        create(:orchestration_agent,
               name: "Emails::ClassifyAgent",
               model: "mistral-large-latest",
               tools: [ "Records::ReadRowsTool" ])
      end

      let(:mistral_tool_call_response) do
        {
          id: "chatcmpl-1", object: "chat.completion", model: "mistral-large-latest",
          choices: [ {
            index: 0,
            message: {
              role: "assistant", content: nil,
              tool_calls: [ { id: "call_abc", type: "function",
                              function: { name: "read_rows",
                                          arguments: { table: "emails", filters: {} }.to_json } } ]
            },
            finish_reason: "tool_calls"
          } ],
          usage: { prompt_tokens: 100, completion_tokens: 20, total_tokens: 120 }
        }
      end

      it "does not return the sentinel for read-only tools" do
        expect(sample.tool_calls.first["result"]).not_to eq("[write tool blocked during sampling]")
      end
    end

    context "when the agent has email tools and is given ids that were never listed" do
      include_context "with gmail configured"

      let(:orchestration_agent) do
        create(:orchestration_agent,
               name: "Emails::ClassifyAgent",
               model: "mistral-large-latest",
               tools: [ "Emails::GetTool", "Emails::AddLabelsTool" ])
      end

      let(:dataset_sample) do
        create(:evaluation_dataset_sample,
               dataset: experiment.dataset,
               input: { "emails" => [ { "id" => "msg_unlisted", "provider" => "gmail" } ] })
      end

      def tool_call_response(call_id, name, arguments)
        {
          id: "chatcmpl-#{call_id}", object: "chat.completion", model: "mistral-large-latest",
          choices: [ {
            index: 0,
            message: {
              role: "assistant", content: nil,
              tool_calls: [ { id: call_id, type: "function",
                              function: { name: name, arguments: arguments.to_json } } ]
            },
            finish_reason: "tool_calls"
          } ],
          usage: { prompt_tokens: 100, completion_tokens: 20, total_tokens: 120 }
        }
      end

      before do
        stub_request(:get, %r{gmail\.googleapis\.com/gmail/v1/users/me/messages/msg_unlisted})
          .to_return(status: 200, body: gmail_message_json(id: "msg_unlisted"), headers: { "Content-Type" => "application/json" })
        stub_request(:post, %r{gmail\.googleapis\.com/gmail/v1/users/me/messages/msg_unlisted/modify})
          .to_return(status: 200, body: { id: "msg_unlisted", labelIds: [ "STARRED" ] }.to_json, headers: { "Content-Type" => "application/json" })
        responses = [
          tool_call_response("call_1", "add_labels", { provider: "gmail", message_id: "msg_unlisted", label_ids: [ "STARRED" ] }),
          tool_call_response("call_2", "get_email", { provider: "gmail", message_id: "msg_unlisted" }),
          mistral_final_response
        ].map { |body| { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } } }
        stub_request(:post, "https://api.mistral.ai/v1/chat/completions").to_return(*responses)
      end

      it "still blocks the write tool with the sentinel" do
        add_labels = sample.tool_calls.find { |call| call["tool_name"] == "add_labels" }

        expect(add_labels["result"]).to eq("[write tool blocked during sampling]")
      end

      it "refuses the unlisted get_email id without any Gmail request" do
        get_email = sample.tool_calls.find { |call| call["tool_name"] == "get_email" }

        expect(get_email["result"]).to match(/list_emails|search_emails/)
        expect(a_request(:any, /gmail\.googleapis\.com/)).not_to have_been_made
      end
    end

    context "when the agent returns output without calling any tools" do
      let(:mistral_no_tool_response) do
        {
          id: "chatcmpl-1", object: "chat.completion", model: "mistral-large-latest",
          choices: [ {
            index: 0,
            message: { role: "assistant", content: final_output },
            finish_reason: "stop"
          } ],
          usage: { prompt_tokens: 50, completion_tokens: 10, total_tokens: 60 }
        }
      end

      before do
        stub_request(:post, "https://api.mistral.ai/v1/chat/completions")
          .to_return(
            status: 200,
            body: mistral_no_tool_response.to_json,
            headers: { "Content-Type" => "application/json" }
          )
      end

      it "creates the sample with an empty tool_calls array" do
        expect(sample.tool_calls).to eq([])
      end

      it "captures the final output" do
        expect(sample.output).to eq(final_output)
      end
    end

    context "when no agent is found for the experiment" do
      it "returns the trial's error as the failure, without a sample" do
        other_experiment = create(:evaluation_experiment)
        other_sample = create(:evaluation_dataset_sample, dataset: other_experiment.dataset)

        result = described_class.call(experiment: other_experiment, dataset_sample: other_sample, prompt: other_experiment.prompt)
        expect(result).to have_attributes(failure?: true, sample: nil)
        expect(result.error).to be_a(Orchestration::AgentNotFound).and have_attributes(message: /No agent found/)
        expect(Evaluation::Sample.count).to eq(0)
      end
    end
  end
end

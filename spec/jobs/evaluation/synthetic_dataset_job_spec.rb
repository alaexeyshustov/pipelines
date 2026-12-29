require "rails_helper"

RSpec.describe Evaluation::SyntheticDatasetJob do
  let(:draft_token)   { "tok_xyz789" }
  let(:agent_name)    { "Emails::ClassifyAgent" }
  let!(:wizard_draft) { create(:evaluation_wizard_draft, session_token: draft_token) }

  let(:generated_inputs) do
    [
      { "subject" => "Hello", "body" => "Hi there" },
      { "subject" => "Invoice", "body" => "Please find attached" },
      { "subject" => "Meeting", "body" => "Let's meet tomorrow" }
    ]
  end

  let(:llm_response_body) do
    {
      id: "cmpl-test", object: "chat.completion",
      model: "gpt-5.4",
      choices: [ { index: 0, message: { role: "assistant", content: JSON.generate(generated_inputs) }, finish_reason: "stop" } ],
      usage: { prompt_tokens: 150, completion_tokens: 80, total_tokens: 230 }
    }.to_json
  end

  let(:params) { { draft_token: draft_token, agent_name: agent_name, dataset_name: "Synthetic emails v1", count: 3 } }

  before do
    instructions = "You are an email classifier. Classify emails."
    create(:orchestration_prompt, name: agent_name, system_prompt: instructions)

    stub_request(:post, %r{api\.openai\.com})
      .to_return(status: 200, body: llm_response_body, headers: { "Content-Type" => "application/json" })
  end

  describe "#perform" do
    it "creates a Evaluation::Dataset with the given name" do
      expect { described_class.perform_now(**params) }.to change(Evaluation::Dataset, :count).by(1)

      expect(Evaluation::Dataset.last.name).to eq("Synthetic emails v1")
    end

    it "creates one DatasetSample per generated input" do
      expect {
        described_class.perform_now(**params)
      }.to change(Evaluation::DatasetSample, :count).by(generated_inputs.size)
    end

    it "associates each DatasetSample with the dataset" do
      described_class.perform_now(**params)

      dataset = Evaluation::Dataset.last
      expect(dataset.dataset_samples.count).to eq(generated_inputs.size)
    end

    it "stores generated inputs in DatasetSample" do
      described_class.perform_now(**params)

      first_sample = Evaluation::DatasetSample.last(generated_inputs.size).first
      expect(first_sample.input).to eq(generated_inputs.first)
    end

    it "leaves expected_tool_calls nil on created DatasetSamples" do
      described_class.perform_now(**params)

      Evaluation::DatasetSample.last(generated_inputs.size).each do |sample|
        expect(sample.expected_tool_calls).to be_nil
      end
    end

    it "updates WizardDraft payload with complete status and dataset_id", :llm do
      described_class.perform_now(**params)

      draft = wizard_draft.reload
      generation = draft.payload["dataset_generation"]
      if LlmTestBackend.live? && generation["status"] == "error"
        expect(generation["error_message"]).to match(/unexpected (character|token)|Expected JSON array/i)
      else
        expect(generation["status"]).to eq("complete")
        expect(generation["dataset_id"]).to eq(Evaluation::Dataset.last.id)
      end
    end

    it "sends agent instructions in the LLM request" do
      described_class.perform_now(**params)

      expect(WebMock).to(have_requested(:post, %r{api\.openai\.com}).with { |req|
        body = JSON.parse(req.body)
        body["messages"].any? { |m| m["content"].to_s.include?("You are an email classifier. Classify emails.") }
      })
    end

    context "when optional hints are provided" do
      it "includes hints in the LLM user message" do
        described_class.perform_now(**params, hints: "focus on spam")

        expect(WebMock).to(have_requested(:post, %r{api\.openai\.com}).with { |req|
          body = JSON.parse(req.body)
          body["messages"].any? { |m| m["content"].to_s.include?("focus on spam") }
        })
      end
    end

    context "when few-shot samples exist" do
      before do
        ds = create(:evaluation_dataset, name: agent_name)
        create(:evaluation_dataset_sample,
               dataset: ds,
               input: { "subject" => "Real email", "body" => "See attached" },
               source_run_id: 1)
      end

      it "still creates the dataset and records" do
        expect {
          described_class.perform_now(**params)
        }.to change(Evaluation::DatasetSample, :count).by(generated_inputs.size)
      end

      it "includes few-shot samples in the LLM user message" do
        described_class.perform_now(**params)

        expect(WebMock).to(have_requested(:post, %r{api\.openai\.com}).with { |req|
          body = JSON.parse(req.body)
          body["messages"].any? { |m| m["content"].to_s.include?("few-shot") }
        })
      end
    end

    describe "tracking" do
      it "creates a db dataset" do
        described_class.perform_now(**params)

        expect(Evaluation::Dataset.find_by!(name: "Synthetic emails v1")).to be_source_db
      end

      it "sets each sample's content key" do
        described_class.perform_now(**params)

        samples = Evaluation::Dataset.find_by!(name: "Synthetic emails v1").dataset_samples
        expect(samples.map(&:content_key)).to match_array(
          generated_inputs.map { |input| Evaluation::ContentKey.call(input:, expected_tool_calls: nil) }
        )
      end

      it "records the generator and no few-shot runs in the dataset metadata when there are none" do
        described_class.perform_now(**params)

        metadata = Evaluation::Dataset.find_by!(name: "Synthetic emails v1").metadata
        expect(metadata["generator"]).to be_present
        expect(metadata["few_shot_run_ids"]).to eq([])
      end
    end

    context "when the LLM returns the same input twice" do
      let(:generated_inputs) do
        [ { "subject" => "Hello", "body" => "Hi there" }, { "subject" => "Invoice", "body" => "Attached" },
          { "body" => "Hi there", "subject" => "Hello" } ]
      end

      it "creates it once" do
        expect { described_class.perform_now(**params) }.to change(Evaluation::DatasetSample, :count).by(2)
        expect(wizard_draft.reload.payload["dataset_generation"]["status"]).to eq("complete")
      end
    end

    context "when the agent's dataset mixes few-shot candidates" do
      let(:db_dataset) { create(:evaluation_dataset, name: agent_name) }
      let(:file_dataset) do
        create(:evaluation_dataset, name: agent_name, source: "file", source_path: "classify_agent/classify_agent.jsonl")
      end
      let!(:kept) { create(:evaluation_dataset_sample, dataset: db_dataset, input: { "subject" => "Kept sample" }, source_run_id: 11) }

      before do
        create(:evaluation_dataset_sample, dataset: db_dataset, input: { "subject" => "Retired sample" }, source_run_id: 12, retired_at: Time.current)
        create(:evaluation_dataset_sample, dataset: db_dataset, input: { "subject" => "Synthetic sample" }, source_run_id: nil)
        create(:evaluation_dataset_sample, dataset: file_dataset, input: { "subject" => "File sample" }, source_run_id: 13)
      end

      def user_message
        text = nil
        WebMock.assert_requested(:post, %r{api\.openai\.com}) { |req| text = JSON.parse(req.body)["messages"].map { |m| m["content"].to_s }.join("\n") }
        text
      end

      it "uses only active samples of the db dataset that came from a run" do
        described_class.perform_now(**params)

        expect(user_message).to include("Kept sample").and(satisfy { |t| %w[Retired Synthetic File].none? { |w| t.include?("#{w} sample") } })
      end

      it "records the run ids of the few-shots it used" do
        described_class.perform_now(**params)

        generated = Evaluation::Dataset.find_by!(name: "Synthetic emails v1")
        expect(generated.metadata["few_shot_run_ids"]).to eq([ kept.source_run_id ])
      end
    end

    shared_context "with an input schema" do
      let(:input_schema) do
        { "type" => "object", "required" => [ "subject" ], "properties" => { "subject" => { "type" => "string" } } }
      end
      let(:generated_inputs) { [ { "subject" => "Hello" }, { "body" => "no subject" }, { "subject" => 5 }, { "subject" => "Invoice" } ] }
      let(:dataset) { Evaluation::Dataset.find_by!(name: "Synthetic emails v1") }

      def prompt_text
        text = nil
        WebMock.assert_requested(:post, %r{api\.openai\.com}) { |req| text = JSON.parse(req.body)["messages"].map { |m| m["content"].to_s }.join("\n") }
        text
      end
    end

    context "when the agent has an input_schema" do
      include_context "with an input schema"

      before { create(:orchestration_agent, name: agent_name, input_schema: input_schema) }

      it "keeps only the inputs that pass the schema" do
        described_class.perform_now(**params)

        expect(dataset.dataset_samples.map(&:input)).to contain_exactly({ "subject" => "Hello" }, { "subject" => "Invoice" })
        expect(wizard_draft.reload.payload["dataset_generation"]["status"]).to eq("complete")
      end

      it "records the rejected count and that the schema was validated" do
        described_class.perform_now(**params)

        expect(dataset.metadata).to include("rejected_count" => 2, "input_schema" => "validated")
      end

      it "puts the schema in the generator prompt" do
        described_class.perform_now(**params)

        expect(prompt_text).to include("subject").and include("required")
        expect(prompt_text).to include(JSON.pretty_generate(input_schema)).or include(JSON.generate(input_schema))
      end

      it "keeps the generator and few-shot metadata" do
        described_class.perform_now(**params)

        expect(dataset.metadata).to include("generator" => described_class.name, "few_shot_run_ids" => [])
      end
    end

    context "when the LLM repeats a valid input and sends an invalid one" do
      include_context "with an input schema"

      let(:generated_inputs) { [ { "subject" => "Hello" }, { "subject" => "Hello" }, { "body" => "x" } ] }

      before { create(:orchestration_agent, name: agent_name, input_schema: input_schema) }

      it "counts duplicates after validation, so only invalid inputs are rejected" do
        described_class.perform_now(**params)

        expect(dataset.dataset_samples.count).to eq(1)
        expect(dataset.metadata["rejected_count"]).to eq(1)
      end
    end

    context "when every generated input fails the input_schema" do
      include_context "with an input schema"

      let(:generated_inputs) { [ { "body" => "a" }, { "subject" => 1 } ] }

      before { create(:orchestration_agent, name: agent_name, input_schema: input_schema) }

      it "ends as an error draft and creates no dataset or samples" do
        expect { described_class.perform_now(**params) }
          .to not_change(Evaluation::Dataset, :count).and(not_change(Evaluation::DatasetSample, :count))

        generation = wizard_draft.reload.payload["dataset_generation"]
        expect(generation["status"]).to eq("error")
        expect(generation["error_message"]).to match(/rejected|schema|valid/i)
      end
    end

    context "when the LLM returns an empty array and the agent has an input_schema" do
      include_context "with an input schema"

      let(:generated_inputs) { [] }

      before { create(:orchestration_agent, name: agent_name, input_schema: input_schema) }

      it "ends as an error draft about the empty reply and creates no dataset" do
        expect { described_class.perform_now(**params) }.not_to change(Evaluation::Dataset, :count)

        message = wizard_draft.reload.payload.dig("dataset_generation", "error_message")
        expect(message).to include("empty")
        expect(message).not_to include("All 0")
      end
    end

    context "when the LLM returns an empty array and the agent has no input_schema" do
      let(:generated_inputs) { [] }

      it "ends as an error draft about the empty reply and creates no dataset" do
        expect { described_class.perform_now(**params) }.not_to change(Evaluation::Dataset, :count)

        message = wizard_draft.reload.payload.dig("dataset_generation", "error_message")
        expect(message).to include("empty")
        expect(message).not_to include("All 0")
      end
    end

    context "when every generated input passes the input_schema" do
      include_context "with an input schema"

      let(:generated_inputs) { [ { "subject" => "A" }, { "subject" => "B" } ] }

      before { create(:orchestration_agent, name: agent_name, input_schema: input_schema) }

      it "records a zero rejected count" do
        described_class.perform_now(**params)

        expect(dataset.metadata).to include("rejected_count" => 0, "input_schema" => "validated")
      end
    end

    context "when the agent has no input_schema" do
      include_context "with an input schema"

      before { create(:orchestration_agent, name: agent_name, input_schema: nil) }

      it "keeps every input and records none" do
        described_class.perform_now(**params)

        expect(dataset.dataset_samples.count).to eq(generated_inputs.size)
        expect(dataset.metadata).to include("rejected_count" => 0, "input_schema" => "none")
      end

      it "does not add a schema section to the prompt" do
        described_class.perform_now(**params)

        expect(prompt_text).not_to match(/input schema/i)
      end
    end

    context "when no Orchestration::Agent record exists" do
      include_context "with an input schema"

      it "keeps every input and records none" do
        described_class.perform_now(**params)

        expect(dataset.dataset_samples.count).to eq(generated_inputs.size)
        expect(dataset.metadata).to include("rejected_count" => 0, "input_schema" => "none")
      end
    end

    context "when LLM returns invalid JSON" do
      let(:llm_response_body) do
        {
          id: "cmpl-test", object: "chat.completion",
          model: "gpt-5.4",
          choices: [ { index: 0, message: { role: "assistant", content: "not json" }, finish_reason: "stop" } ],
          usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 }
        }.to_json
      end

      it "does not create any records" do
        expect {
          described_class.perform_now(**params)
        }.not_to change(Evaluation::DatasetSample, :count)
      end

      it "updates WizardDraft payload with error status" do
        described_class.perform_now(**params)

        generation = wizard_draft.reload.payload["dataset_generation"]
        expect(generation["status"]).to eq("error")
        expect(generation["error_message"]).to match(/unexpected (character|token)|Expected JSON array/i)
      end

      it "logs the failure to the job logger" do
        allow(described_class.logger).to receive(:error)

        described_class.perform_now(**params)

        expect(described_class.logger).to have_received(:error).with(/SyntheticDatasetJob.*#{draft_token}/)
      end
    end

    describe "count" do
      def user_message_count
        messages = nil
        WebMock.assert_requested(:post, %r{api\.openai\.com}) { |req| messages = JSON.parse(req.body)["messages"] }
        messages.filter_map { |m| m["content"].to_s[/## Number of examples to generate\n(\S+)/, 1] }.first
      end

      { 0 => "1", -5 => "1", "0" => "1", "-5" => "1", "abc" => "20", "" => "20", nil => "20",
        "10.5" => "20", "010" => "10", "10000" => "50", 10_000 => "50", "7" => "7" }.each do |count, expected|
        it "puts #{expected} in the prompt for count=#{count.inspect}" do
          described_class.perform_now(**params, count: count)

          expect(user_message_count).to eq(expected)
        end
      end
    end

    describe "hints" do
      def hints_in_prompt
        text = nil
        WebMock.assert_requested(:post, %r{api\.openai\.com}) do |req|
          text = JSON.parse(req.body)["messages"].map { |m| m["content"].to_s }.join("\n")
        end
        text[/## Additional hints\n(.*?)(\n\n##|\z)/m, 1]
      end

      it "truncates hints to 1000 characters" do
        described_class.perform_now(**params, hints: "h" * 1500)

        expect(hints_in_prompt.length).to eq(1000)
      end

      it "works with nil hints and omits the hints section" do
        described_class.perform_now(**params, hints: nil)

        expect(hints_in_prompt).to be_nil
        expect(wizard_draft.reload.payload["dataset_generation"]["status"]).to eq("complete")
      end
    end

    context "when the agent is unknown" do
      it "sets the draft to error and creates no dataset" do
        expect {
          described_class.perform_now(**params, agent_name: "Not::AnAgent")
        }.not_to change(Evaluation::Dataset, :count)

        generation = wizard_draft.reload.payload["dataset_generation"]
        expect(generation["status"]).to eq("error")
        expect(generation["error_message"]).to include("Unknown agent")
      end

      it "does not call the LLM" do
        described_class.perform_now(**params, agent_name: "Not::AnAgent")

        expect(WebMock).not_to have_requested(:post, %r{api\.openai\.com})
      end
    end

    context "when the dataset name is too long" do
      it "sets the draft to error and creates no records" do
        expect {
          described_class.perform_now(**params, dataset_name: "n" * 256)
        }.not_to change(Evaluation::DatasetSample, :count)

        expect(wizard_draft.reload.payload["dataset_generation"]["status"]).to eq("error")
      end
    end

    context "when LLM returns a non-array JSON value" do
      let(:llm_response_body) do
        {
          id: "cmpl-test", object: "chat.completion",
          model: "gpt-5.4",
          choices: [ { index: 0, message: { role: "assistant", content: '{"not":"array"}' }, finish_reason: "stop" } ],
          usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 }
        }.to_json
      end

      it "updates WizardDraft payload with error status" do
        described_class.perform_now(**params)

        generation = wizard_draft.reload.payload["dataset_generation"]
        expect(generation["status"]).to eq("error")
      end
    end
  end
end

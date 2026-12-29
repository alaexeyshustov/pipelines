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

  let(:reply) { JSON.generate(generated_inputs) }

  let(:params) { { draft_token: draft_token, agent_name: agent_name, dataset_name: "Synthetic emails v1", count: 3 } }

  before do
    instructions = "You are an email classifier. Classify emails."
    create(:orchestration_prompt, name: agent_name, system_prompt: instructions)

    stub_replies reply
  end

  def sent_text = sent_texts.join("\n")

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

      expect(sent_text).to include("You are an email classifier. Classify emails.")
    end

    context "when optional hints are provided" do
      it "includes hints in the LLM user message" do
        described_class.perform_now(**params, hints: "focus on spam")

        expect(sent_text).to include("focus on spam")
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

        expect(sent_text).to include("few-shot")
      end
    end

    context "when LLM returns invalid JSON" do
      let(:reply) { "not json" }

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
      def user_message_count = sent_text[/## Number of examples to generate\n(\S+)/, 1]

      { 0 => "1", -5 => "1", "0" => "1", "-5" => "1", "abc" => "20", "" => "20", nil => "20",
        "10.5" => "20", "010" => "10", "10000" => "50", 10_000 => "50", "7" => "7" }.each do |count, expected|
        it "puts #{expected} in the prompt for count=#{count.inspect}" do
          described_class.perform_now(**params, count: count)

          expect(user_message_count).to eq(expected)
        end
      end
    end

    describe "hints" do
      def hints_in_prompt = sent_text[/## Additional hints\n(.*?)(\n\n##|\z)/m, 1]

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

        expect(asked_chats).to be_empty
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
      let(:reply) { '{"not":"array"}' }

      it "updates WizardDraft payload with error status" do
        described_class.perform_now(**params)

        generation = wizard_draft.reload.payload["dataset_generation"]
        expect(generation["status"]).to eq("error")
      end
    end
  end
end

require "rails_helper"

RSpec.describe Evaluation::PromptCreator do
  let(:origin) { Evaluation::Prompt::Origin.new(kind: "snapshot", source_prompt_id: nil, source_experiment_id: nil) }
  let(:attributes) { { name: "Emails::ClassifyAgent", system_prompt: "sys", user_prompt: "{{input}}", output_schema: nil, origin: origin } }

  describe ".call" do
    it "creates the prompt" do
      expect { described_class.call(**attributes) }.to change(Evaluation::Prompt, :count).by(1)
    end

    it "records the origin on the new prompt" do
      fork = Evaluation::Prompt::Origin.new(kind: "fork", source_prompt_id: 7, source_experiment_id: nil)
      prompt = described_class.call(**attributes, origin: fork).prompt
      expect(prompt.reload.origin).to eq(fork)
    end

    it "requires an origin" do
      expect { described_class.call(**attributes.except(:origin)) }.to raise_error(ArgumentError, /origin/)
    end

    it "enqueues PromptAutoEvalJob for the new prompt" do
      expect { described_class.call(**attributes) }
        .to(have_enqueued_job(Evaluation::PromptAutoEvalJob).with { |prompt_id:| expect(prompt_id).to eq(Evaluation::Prompt.last.id) })
    end

    it "raises and does not enqueue when the prompt is invalid" do
      expect { described_class.call(**attributes, user_prompt: "") }
        .to raise_error(ActiveRecord::RecordInvalid).and not_have_enqueued_job(Evaluation::PromptAutoEvalJob)
    end
  end
end

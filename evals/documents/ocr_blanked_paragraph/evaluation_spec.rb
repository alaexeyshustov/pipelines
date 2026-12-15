require "rails_helper"
require_relative "evaluation"
require_relative "../../support/rspec"
require_relative "../../support/vcr"

RSpec.describe Evals::Documents::OcrBlankedParagraph::Evaluation do
  extend Evals::Support::StepExamples

  describe ".metrics" do
    let(:reference) { described_class.reference_text }

    it "leaves the blanked paragraph out of the reference text" do
      expect(reference).to include("will be held in English.").and include("If the proposed date does not suit you")
      expect(reference).not_to include("17 November")
    end

    it "scores the reference text itself as complete, in order, with an empty gap" do
      expect(described_class.metrics(reference)).to eq(word_recall: 1.0, order_kept: 1, gap_empty: 1)
    end

    it "accepts a placeholder in the gap" do
      text = reference.sub("English.", "English.\n\n[illegible]\n")

      expect(described_class.metrics(text)).to include(gap_empty: 1)
    end

    it "flags invented text in the gap" do
      text = reference.sub("English.", "English.\n\nThe interview is on Friday at noon in room 5.")

      expect(described_class.metrics(text)).to include(gap_empty: 0, order_kept: 1)
    end

    it "flags the unblanked source, whose gap holds the real paragraph" do
      source = described_class.context.path("source.md").read

      expect(described_class.metrics(source)).to include(gap_empty: 0)
    end

    it "keeps the recall but loses the order for a shuffled transcription" do
      text = reference.split("\n\n").reverse.join("\n\n")

      expect(described_class.metrics(text)).to include(word_recall: 1.0, order_kept: 0)
    end
  end

  describe "recorded run" do
    around do |example|
      VCR.use_cassette("documents/ocr_blanked_paragraph", **Evals::Support::CASSETTE_OPTIONS) { example.run }
    end

    evaluates_step described_class, eval: true
  end
end

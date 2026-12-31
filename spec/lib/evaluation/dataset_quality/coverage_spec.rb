require "rails_helper"

# Contract (pure, no database, no LLM):
#   Coverage.call(verdicts:)      verdicts are [{ hint:, covered:, sample_ids: }] in hint order (CoverageJudge's output)
#     -> { status: "ok", hints: [{ hint:, covered:, sample_ids: }], uncovered: [hint strings] }
#     -> { status: "no_hints", hints: [], uncovered: [] } for no verdicts
#   Coverage.too_large            -> { status: "too_large", hints: [], uncovered: [] }
#   Coverage.unavailable(error)   -> { status: "unavailable", error: "<class name>", hints: [], uncovered: [] }
RSpec.describe "Evaluation::DatasetQuality::Coverage" do
  let(:described_class) { Evaluation::DatasetQuality::Coverage } # constant missing until implemented; keep the failure per example

  describe ".call" do
    it "keeps the verdicts in order and lists the uncovered hints", :aggregate_failures do
      verdicts = [ { hint: "long threads", covered: true, sample_ids: [ 3, 5 ] },
                   { hint: "spam", covered: false, sample_ids: [] },
                   { hint: "non-English", covered: false, sample_ids: [] } ]

      expect(described_class.call(verdicts:)).to eq(status: "ok", hints: verdicts, uncovered: [ "spam", "non-English" ])
    end

    it "has no uncovered hints when all are covered" do
      verdicts = [ { hint: "spam", covered: true, sample_ids: [ 1 ] } ]

      expect(described_class.call(verdicts:)).to include(status: "ok", uncovered: [])
    end

    it "is no_hints without verdicts" do
      expect(described_class.call(verdicts: [])).to eq(status: "no_hints", hints: [], uncovered: [])
    end

    it "does not alter its input" do
      verdicts = [ { hint: "spam", covered: false, sample_ids: [] } ].freeze

      expect { described_class.call(verdicts:) }.not_to raise_error
    end
  end

  describe ".too_large" do
    it { expect(described_class.too_large).to eq(status: "too_large", hints: [], uncovered: []) }
  end

  describe ".unavailable" do
    it "carries the error class name" do
      expect(described_class.unavailable("Faraday::ConnectionFailed"))
        .to eq(status: "unavailable", error: "Faraday::ConnectionFailed", hints: [], uncovered: [])
    end
  end
end

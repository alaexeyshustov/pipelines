require "rails_helper"

RSpec.describe Evaluation::WeightedGrade do
  let(:accuracy) { build(:evaluation_metric, name: "accuracy", weight: 3.0) }
  let(:tone) { build(:evaluation_metric, name: "tone", weight: 1.0) }

  it "is the weighted mean of the per-metric scores" do
    result = described_class.call(scores: { "accuracy" => 1.0, "tone" => 0.0 }, metrics: [ accuracy, tone ])
    expect(result).to eq(0.75)
  end

  it "skips nil scores" do
    result = described_class.call(scores: { "accuracy" => 0.5, "tone" => nil }, metrics: [ accuracy, tone ])
    expect(result).to eq(0.5)
  end

  it "skips scores without a matching metric" do
    result = described_class.call(scores: { "accuracy" => 0.4, "gone" => 1.0 }, metrics: [ accuracy ])
    expect(result).to be_within(1e-9).of(0.4)
  end

  it "skips metrics with a weight of zero or less" do
    muted = build(:evaluation_metric, name: "muted", weight: 0.0)
    negative = build(:evaluation_metric, name: "negative", weight: -2.0)
    result = described_class.call(scores: { "accuracy" => 0.4, "muted" => 1.0, "negative" => 1.0 }, metrics: [ accuracy, muted, negative ])
    expect(result).to be_within(1e-9).of(0.4)
  end

  it "returns nil when the total weight is zero" do
    muted = build(:evaluation_metric, name: "muted", weight: 0.0)
    expect(described_class.call(scores: { "muted" => 1.0 }, metrics: [ muted ])).to be_nil
  end

  it "returns nil when nothing is gradeable" do
    expect(described_class.call(scores: { "tone" => nil }, metrics: [ tone ])).to be_nil
    expect(described_class.call(scores: {}, metrics: [])).to be_nil
  end
end

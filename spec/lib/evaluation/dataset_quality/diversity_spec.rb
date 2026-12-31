require "rails_helper"

RSpec.describe "Evaluation::DatasetQuality::Diversity" do
  let(:described_class) { Evaluation::DatasetQuality::Diversity } # constant missing until implemented; keep the failure per example

  # Contract: Diversity.call(vectors:)
  #   vectors   Hash{sample_id => Array<Float>}
  #   returns   { status: "ok", mean_distance: Float, samples: n }  mean pairwise cosine distance (1 - cosine), 4 places
  #             { status: "insufficient", mean_distance: nil, samples: n } with fewer than two vectors
  it "is 0 for identical vectors" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ], 2 => [ 2.0, 0.0 ] }))
      .to eq(status: "ok", mean_distance: 0.0, samples: 2)
  end

  it "is 1 for orthogonal vectors" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ], 2 => [ 0.0, 1.0 ] })).to include(status: "ok", mean_distance: 1.0)
  end

  it "averages the distance over all pairs" do
    result = described_class.call(vectors: { 1 => [ 1.0, 0.0, 0.0 ], 2 => [ 1.0, 0.0, 0.0 ], 3 => [ 0.0, 1.0, 0.0 ] })

    expect(result).to include(mean_distance: be_within(0.0001).of(2.0 / 3), samples: 3)
  end

  it "is insufficient with a single vector" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ] })).to eq(status: "insufficient", mean_distance: nil, samples: 1)
  end

  it "is insufficient with no vectors" do
    expect(described_class.call(vectors: {})).to eq(status: "insufficient", mean_distance: nil, samples: 0)
  end
end

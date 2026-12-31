require "rails_helper"

RSpec.describe "Evaluation::DatasetQuality::NearDuplicates" do
  let(:described_class) { Evaluation::DatasetQuality::NearDuplicates } # constant missing until implemented; keep the failure per example

  # Contract: NearDuplicates.call(vectors:, exclude: [], threshold: 0.95)
  #   vectors   Hash{sample_id => Array<Float>}
  #   exclude   Array<Array<id>>: id sets already reported as exact duplicates; a pair inside one set is skipped
  #   returns   { pairs: [{ sample_ids: [low, high], similarity: Float }] }, similarity rounded to 4 places (cosine),
  #             each pair once, sorted by sample_ids; pairs with similarity >= threshold only.
  def at(similarity) = [ similarity, Math.sqrt(1 - (similarity**2)) ]

  it "reports a pair at or above the threshold once, with ascending ids" do
    result = described_class.call(vectors: { 2 => [ 1.0, 0.0 ], 1 => at(0.97) })

    expect(result[:pairs]).to match([ { sample_ids: [ 1, 2 ], similarity: be_within(0.0001).of(0.97) } ])
  end

  it "ignores pairs below the threshold" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ], 2 => at(0.9) })).to eq(pairs: [])
  end

  it "treats a similarity exactly at the threshold as a pair" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ], 2 => [ 1.0, 0.0 ] }, threshold: 1.0)[:pairs].size).to eq(1)
  end

  it "honours a custom threshold" do
    result = described_class.call(vectors: { 1 => [ 1.0, 0.0 ], 2 => at(0.9) }, threshold: 0.85)

    expect(result[:pairs].pluck(:sample_ids)).to eq([ [ 1, 2 ] ])
  end

  it "skips pairs inside an excluded id set (exact duplicates)" do
    vectors = { 1 => [ 1.0, 0.0 ], 2 => [ 1.0, 0.0 ], 3 => [ 1.0, 0.0 ] }

    expect(described_class.call(vectors:, exclude: [ [ 1, 2 ] ])[:pairs].pluck(:sample_ids))
      .to eq([ [ 1, 3 ], [ 2, 3 ] ])
  end

  it "does not exclude a pair that only shares one id with a set" do
    vectors = { 1 => [ 1.0, 0.0 ], 3 => [ 1.0, 0.0 ] }

    expect(described_class.call(vectors:, exclude: [ [ 1, 2 ] ])[:pairs].size).to eq(1)
  end

  it "sorts pairs by sample ids" do
    vectors = { 5 => [ 1.0, 0.0 ], 1 => [ 1.0, 0.0 ], 3 => [ 1.0, 0.0 ] }

    expect(described_class.call(vectors:)[:pairs].pluck(:sample_ids)).to eq([ [ 1, 3 ], [ 1, 5 ], [ 3, 5 ] ])
  end

  it "returns no pairs for fewer than two vectors" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ] })).to eq(pairs: [])
    expect(described_class.call(vectors: {})).to eq(pairs: [])
  end
end

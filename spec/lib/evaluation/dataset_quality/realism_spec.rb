require "rails_helper"

RSpec.describe "Evaluation::DatasetQuality::Realism" do
  let(:described_class) { Evaluation::DatasetQuality::Realism } # constant missing until implemented; keep the failure per example

  # Contract: Realism.call(vectors:, production_vectors:)
  #   vectors, production_vectors   Hash{id => Array<Float>}
  #   Each sample scores its best cosine similarity against any production vector.
  #   returns { status: "ok", mean:, min:, least_realistic: [ids, lowest score first, ties by id, at most 5] }
  #           (mean/min rounded to 4 places)
  #           { status: "no_production", mean: nil, min: nil, least_realistic: [] } when production_vectors is empty
  #           { status: "insufficient", mean: nil, min: nil, least_realistic: [] } when vectors is empty
  def at(similarity) = [ similarity, Math.sqrt(1 - (similarity**2)) ]

  it "scores each sample by its best production match" do
    result = described_class.call(
      vectors: { 1 => at(0.8), 2 => [ 1.0, 0.0 ] },
      production_vectors: { 100 => [ 1.0, 0.0 ], 101 => [ 0.0, 1.0 ] }
    )

    expect(result).to include(status: "ok", min: be_within(0.0001).of(0.8), mean: be_within(0.0001).of(0.9))
  end

  it "lists the least realistic samples first" do
    result = described_class.call(
      vectors: { 1 => at(0.9), 2 => at(0.2), 3 => at(0.5) }, production_vectors: { 100 => [ 1.0, 0.0 ] }
    )

    expect(result[:least_realistic]).to eq([ 2, 3, 1 ])
  end

  it "caps the list at five and breaks ties by id" do
    vectors = (1..7).index_with { |_id| [ 0.0, 1.0 ] }

    expect(described_class.call(vectors:, production_vectors: { 100 => [ 1.0, 0.0 ] })[:least_realistic]).to eq([ 1, 2, 3, 4, 5 ])
  end

  it "reports no_production without production vectors" do
    expect(described_class.call(vectors: { 1 => [ 1.0, 0.0 ] }, production_vectors: {}))
      .to eq(status: "no_production", mean: nil, min: nil, least_realistic: [])
  end

  it "is insufficient without sample vectors" do
    expect(described_class.call(vectors: {}, production_vectors: { 100 => [ 1.0, 0.0 ] }))
      .to eq(status: "insufficient", mean: nil, min: nil, least_realistic: [])
  end
end

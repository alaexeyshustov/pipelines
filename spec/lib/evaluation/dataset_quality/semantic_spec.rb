require "rails_helper"

RSpec.describe "Evaluation::DatasetQuality::Semantic" do
  include EmbeddingHelpers

  # Contract: Semantic.call(dataset:, embedder: Embeddings::Embed)
  #   embedder responds to #call(records) and stores Embedding rows (Embeddings::Embed.call(records) does).
  #   Embeds the active samples (plus the agent's production samples) then reads the vectors back from Embedding.
  #   returns { near_duplicates:, diversity:, realism: }, each a Hash with a :status String:
  #     near_duplicates { status: "ok", pairs: [...] }   (pairs exclude Duplicates' exact groups)
  #     diversity       { status: "ok"|"insufficient", mean_distance:, samples: }
  #     realism         Realism's result, or { status: "not_applicable" } on a production dataset
  #     all three       { status: "too_large", samples: n } above MAX_SAMPLES (500) active samples, no embedder call
  #                     { status: "unavailable", error: "<ExceptionClass name>" } when the embedder raises
  let(:described_class) { Evaluation::DatasetQuality::Semantic } # constant missing until implemented; keep the failure per example
  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:dataset) { create(:evaluation_dataset, agent_name:) }
  let(:calls) { [] }
  let(:vectors) { {} } # sample => vector, filled per example
  let(:embedder) do
    lambda do |records|
      calls << records.map(&:id)
      records.each { |record| embed_as(record, vectors.fetch(record)) }
    end
  end

  def sample(input, vector, dataset: self.dataset, **attrs)
    create(:evaluation_dataset_sample, dataset:, input: { "email" => input }, **attrs).tap { |s| vectors[s] = vector }
  end

  def production_dataset = create(:evaluation_dataset, agent_name:, source: "db")

  def result = described_class.call(dataset:, embedder:)

  it "reports near-duplicates, diversity and realism for active samples" do
    a = sample("a", unit_vector(0))
    b = sample("b", unit_vector(0))
    c = sample("c", unit_vector(1))
    sample("prod", unit_vector(0), dataset: production_dataset, source_run_id: 11)

    expect(result).to match(
      near_duplicates: { status: "ok", pairs: [ { sample_ids: [ a.id, b.id ], similarity: 1.0 } ] },
      diversity: include(status: "ok", samples: 3),
      realism: include(status: "ok", least_realistic: [ c.id, a.id, b.id ], min: 0.0)
    )
  end

  it "leaves retired samples out" do
    sample("a", unit_vector(0))
    sample("gone", unit_vector(0), retired_at: Time.current)

    expect(result[:diversity]).to include(status: "insufficient", samples: 1)
  end

  it "embeds the dataset's samples and the production samples in one call" do
    a = sample("a", unit_vector(0))
    prod = sample("prod", unit_vector(0), dataset: production_dataset, source_run_id: 11)

    result

    expect(calls.flatten).to contain_exactly(a.id, prod.id)
  end

  it "reports no_production when the agent has no production samples" do
    sample("a", unit_vector(0))
    sample("other agent", unit_vector(0), dataset: create(:evaluation_dataset, agent_name: "Other::Agent"), source_run_id: 1)
    sample("file", unit_vector(0), dataset: create(:evaluation_dataset, agent_name:, source: "file"), source_run_id: 2)

    expect(result[:realism]).to include(status: "no_production")
  end

  it "does not count retired or seedless production samples as production" do
    sample("a", unit_vector(0))
    prod = production_dataset
    sample("retired", unit_vector(0), dataset: prod, source_run_id: 1, retired_at: Time.current)
    sample("authored", unit_vector(0), dataset: prod)

    expect(result[:realism]).to include(status: "no_production")
  end

  it "marks realism not_applicable for a production dataset and still checks the rest" do
    sample("a", unit_vector(0), source_run_id: 7)
    sample("b", unit_vector(0), source_run_id: 8)

    expect(result).to include(realism: { status: "not_applicable" }, near_duplicates: include(status: "ok"))
  end

  it "is too_large above the cap, without embedding" do
    stub_const("Evaluation::DatasetQuality::Semantic::MAX_SAMPLES", 2)
    3.times { |i| sample("s#{i}", unit_vector(i)) }

    expect(result).to eq(%i[near_duplicates diversity realism].index_with { { status: "too_large", samples: 3 } })
    expect(calls).to be_empty
  end

  it "is unavailable with the error class when embedding raises" do
    sample("a", unit_vector(0))
    failing = ->(_records) { raise Faraday::ConnectionFailed, "down" }

    expect(described_class.call(dataset:, embedder: failing)).to eq(
      %i[near_duplicates diversity realism].index_with { { status: "unavailable", error: "Faraday::ConnectionFailed" } }
    )
  end

  it "does not touch dataset or sample rows" do
    sample("a", unit_vector(0))

    expect { result }.to not_change(Evaluation::DatasetSample, :count).and(not_change(Evaluation::Dataset, :count))
  end

  describe "with the real embedder" do
    let(:embedder) { Embeddings::Embed }

    before { stub_ollama_embeddings(unit_vector(0)) }

    it "embeds once and makes no new embedding calls on a second run" do
      sample("a", unit_vector(0))
      sample("b", unit_vector(0))

      described_class.call(dataset:, embedder:)
      described_class.call(dataset:, embedder:)

      expect(a_request(:post, EmbeddingHelpers::OLLAMA_EMBEDDINGS_URL)).to have_been_made.once
    end
  end
end

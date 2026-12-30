require "rails_helper"

RSpec.describe "Evaluation::DatasetQuality::Semantic" do
  include EmbeddingHelpers

  # Contract: Semantic.call(dataset:, embedder: Embeddings::Embed)
  #   embedder responds to #call(records) and stores Embedding rows (Embeddings::Embed.call(records) does).
  #   Embeds the active samples (plus the agent's production samples) then reads the vectors back from Embedding.
  #   returns { near_duplicates:, diversity:, realism:, coverage: }; the first three each a Hash with a :status String:
  #     near_duplicates { status: "ok", pairs: [...] }   (pairs exclude Duplicates' exact groups)
  #     diversity       { status: "ok"|"insufficient", mean_distance:, samples: }
  #     realism         Realism's result, or { status: "not_applicable" } on a production dataset
  #     all three       { status: "too_large", samples: n } above MAX_SAMPLES (500) active samples, no embedder call
  #                     { status: "unavailable", error: "<ExceptionClass name>" } when the embedder raises
  #   coverage is independent of embedding (it never calls the embedder and survives its failure): the dataset's
  #     metadata["hints"] judged by Evaluation::CoverageJudge over the active samples, shaped by DatasetQuality::Coverage:
  #     no hints -> no_hints (no chat); judge TooLarge -> too_large; any other judge error -> unavailable with its class.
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
      realism: include(status: "ok", least_realistic: [ c.id, a.id, b.id ], min: 0.0),
      coverage: { status: "no_hints", hints: [], uncovered: [] }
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

  it "calls the embedder once per slice of records", :aggregate_failures do
    stub_const("Evaluation::DatasetQuality::Semantic::EMBED_SLICE", 2)
    samples = Array.new(3) { |i| sample("s#{i}", unit_vector(0)) }

    result

    expect(calls.map(&:size)).to eq([ 2, 1 ])
    expect(calls.flatten).to eq(samples.map(&:id))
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

    expect(result).to eq(%i[near_duplicates diversity realism].index_with { { status: "too_large", samples: 3 } }
                           .merge(coverage: { status: "no_hints", hints: [], uncovered: [] }))
    expect(calls).to be_empty
  end

  it "is unavailable with the error class when embedding raises" do
    sample("a", unit_vector(0))
    failing = ->(_records) { raise Faraday::ConnectionFailed, "down" }

    expect(described_class.call(dataset:, embedder: failing)).to eq(
      %i[near_duplicates diversity realism].index_with { { status: "unavailable", error: "Faraday::ConnectionFailed" } }
        .merge(coverage: { status: "no_hints", hints: [], uncovered: [] })
    )
  end

  describe "coverage" do
    let(:hints) { [ "long threads", "spam" ] }
    let(:dataset) { create(:evaluation_dataset, agent_name:, metadata: { "hints" => hints }) }
    let!(:thread_sample) { sample("thread", unit_vector(0)) }
    let(:reply) do
      { hints: [ { hint: "long threads", covered: true, sample_ids: [ thread_sample.id ] }, { hint: "spam", covered: false, sample_ids: [] } ] }
    end

    before { stub_replies JSON.generate(reply) }

    it "judges the hints against the active samples", :aggregate_failures do
      expect(result[:coverage]).to eq(
        status: "ok", uncovered: [ "spam" ],
        hints: [ { hint: "long threads", covered: true, sample_ids: [ thread_sample.id ] }, { hint: "spam", covered: false, sample_ids: [] } ]
      )
      expect(asked_chats.size).to eq(1)
    end

    it "does not send retired samples" do
      sample("RETIRED-TEXT", unit_vector(1), retired_at: Time.current)

      result

      expect(sent_texts.join).not_to include("RETIRED-TEXT")
    end

    it "makes no chat call and reports no_hints when the dataset has none", :aggregate_failures do
      dataset.update!(metadata: {})

      expect(result[:coverage]).to eq(status: "no_hints", hints: [], uncovered: [])
      expect(asked_chats).to be_empty
    end

    it "reports too_large when the samples exceed the judge budget", :aggregate_failures do
      stub_const("Evaluation::CoverageJudge::MAX_CHARS", 1)

      expect(result[:coverage]).to eq(status: "too_large", hints: [], uncovered: [])
      expect(asked_chats).to be_empty
    end

    it "is unavailable with the error class when the reply cannot be parsed" do
      stub_replies "not json"

      expect(result[:coverage]).to eq(status: "unavailable", error: "Evaluation::CoverageJudge::InvalidReply", hints: [], uncovered: [])
    end

    it "is unavailable when the model call fails" do
      stub_replies RubyLLM::UnauthorizedError.new("boom")

      expect(result[:coverage]).to include(status: "unavailable", error: be_a(String).and(be_present))
    end

    it "keeps the embedding checks when the judge fails" do
      stub_replies "not json"

      expect(result[:diversity]).to include(status: "insufficient", samples: 1)
    end

    it "keeps coverage when embedding fails", :aggregate_failures do
      failing = ->(_records) { raise Faraday::ConnectionFailed, "down" }
      outcome = described_class.call(dataset:, embedder: failing)

      expect(outcome[:near_duplicates]).to include(status: "unavailable")
      expect(outcome[:coverage]).to include(status: "ok")
    end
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

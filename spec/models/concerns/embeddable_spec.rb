require "rails_helper"

RSpec.describe Embeddable do
  include EmbeddingHelpers

  before { stub_ollama_embeddings(unit_vector(0)) }

  describe ".semantic_search" do
    it "returns the nearest records, nearest first" do
      near = create(:email)
      far = create(:email)
      embed_as(far, unit_vector(1))
      embed_as(near, unit_vector(0))

      expect(Email.semantic_search("q").map(&:embeddable)).to eq([ near, far ])
    end

    it "only returns records inside the relation it is called on" do
      kept = create(:email, subject: "kept")
      other = create(:email, subject: "other")
      [ kept, other ].each { |email| embed_as(email, unit_vector(0)) }

      expect(Email.where(id: kept.id).semantic_search("q").map(&:embeddable)).to eq([ kept ])
    end

    it "skips embeddings whose record no longer exists" do
      orphan = create(:email)
      alive = create(:email)
      [ orphan, alive ].each { |email| embed_as(email, unit_vector(0)) }
      Email.where(id: orphan.id).delete_all

      expect(Email.semantic_search("q").map(&:embeddable)).to eq([ alive ])
    end

    it "embeds the query through Mistral and searches its vectors when that is the configured model" do
      Setting.create!(key: "embedding_model", value: "mistral-embed")
      stub_mistral_embeddings(unit_vector(0))
      mistral_hit = create(:email)
      embed_as(mistral_hit, unit_vector(0), model: "mistral-embed")
      embed_as(create(:email), unit_vector(0), model: "qwen3-embedding:0.6b")

      expect(Email.semantic_search("q").map(&:embeddable)).to eq([ mistral_hit ])
      mistral_query = { "model" => "mistral-embed", "input" => [ "q" ] }
      expect(a_request(:post, EmbeddingHelpers::MISTRAL_EMBEDDINGS_URL).with(body: mistral_query)).to have_been_made.once
      expect(a_request(:post, EmbeddingHelpers::OLLAMA_EMBEDDINGS_URL)).not_to have_been_made
    end
  end

  describe ".hybrid_search" do
    it "fuses FTS and vector hits inside the relation and ignores orphaned embeddings" do
      kept = create(:email, body: "salary here")
      other = create(:email, body: "salary there")
      orphan = create(:email, body: "salary gone")
      [ kept, other, orphan ].each { |email| embed_as(email, unit_vector(0)) }
      Email.where(id: orphan.id).delete_all

      expect(Email.where(id: kept.id).hybrid_search("salary").map(&:record)).to eq([ kept ])
      expect(Email.hybrid_search("salary").map(&:record)).to contain_exactly(kept, other)
    end
  end

  describe ".ranked_search" do
    let!(:strong) { create(:email, subject: "salary salary", body: "salary talk") }
    let!(:weak) { create(:email, subject: "Hello", body: "salary maybe, plus a long text " * 3) }

    before do
      embed_as(strong, unit_vector(0))
      embed_as(weak, unit_vector(1))
    end

    it "ranks text matches by bm25 with snippets" do
      hits = Email.ranked_search("salary", mode: :text)

      expect(hits.map(&:record)).to eq([ strong, weak ])
      expect(hits.first.rank).to be < hits.last.rank
      expect(hits.first.snippet).to include("[[salary]]")
    end

    it "ranks semantic matches by cosine distance without snippets" do
      hits = Email.ranked_search("q", mode: :semantic)

      expect(hits.map(&:record)).to eq([ strong, weak ])
      expect(hits.map(&:rank)).to eq(Email.semantic_search("q").map(&:neighbor_distance))
      expect(hits.map(&:snippet)).to all(be_nil)
    end

    it "ranks hybrid matches by the negated fused score" do
      hits = Email.ranked_search("salary", mode: :hybrid)

      expect(hits.map(&:record)).to eq([ strong, weak ])
      expect(hits.map(&:rank)).to eq(Email.hybrid_search("salary").map { |hit| -hit.score })
      expect(hits.first.snippet).to include("[[salary]]")
    end

    it "respects the limit" do
      expect(Email.ranked_search("salary", mode: :hybrid, limit: 1).size).to eq(1)
    end

    it "raises on an unknown mode" do
      expect { Email.ranked_search("salary", mode: :fuzzy) }.to raise_error(ArgumentError, /fuzzy/)
    end
  end
end

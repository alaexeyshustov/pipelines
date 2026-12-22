module Embeddable
  extend ActiveSupport::Concern

  Hybrid = Data.define(:record, :score, :snippet)
  Ranked = Data.define(:record, :rank, :snippet)

  included do
    has_many :embeddings, as: :embeddable, dependent: :destroy
  end

  class_methods do
    def without_embedding(model:)
      where.not(id: Embedding.where(embeddable_type: polymorphic_name, model:).select(:embeddable_id))
    end

    def semantic_search(query, limit: 20)
      return [] if query.blank?

      ref = LlmModels.embedding_ref
      Embedding.nearest(Embeddings::Client.query(query.to_s, model: ref), type: polymorphic_name, model: ref.model, scope: all, limit:)
    end

    def hybrid_search(query, limit: 20)
      matches = fts_search(query, limit:).index_by { |match| match.record.id }
      neighbours = semantic_search(query, limit:).index_by { |neighbour| neighbour.embeddable.id }
      fuse(matches, neighbours).first(limit)
    end

    def ranked_search(query, mode: :text, limit: 20)
      case mode
      when :text then text_ranked(query, limit)
      when :semantic then semantic_ranked(query, limit)
      when :hybrid then hybrid_ranked(query, limit)
      else raise ArgumentError, "Unknown search mode: #{mode.inspect}"
      end
    end

    private

    def text_ranked(query, limit)
      fts_search(query, limit:).map { |m| Ranked.new(record: m.record, rank: m.rank, snippet: m.snippet) }
    end

    def semantic_ranked(query, limit)
      semantic_search(query, limit:).map { |n| Ranked.new(record: n.embeddable, rank: n.neighbor_distance, snippet: nil) }
    end

    def hybrid_ranked(query, limit)
      hybrid_search(query, limit:).map { |h| Ranked.new(record: h.record, rank: -h.score, snippet: h.snippet) }
    end

    def fuse(matches, neighbours)
      Neighbor::Reranking.rrf(matches.keys, neighbours.keys).map { |hit| fused_hit(hit[:score], matches[hit[:result]], neighbours[hit[:result]]) }
    end

    def fused_hit(score, match, neighbour)
      Hybrid.new(record: match ? match.record : neighbour.embeddable, score:, snippet: match&.snippet)
    end
  end
end

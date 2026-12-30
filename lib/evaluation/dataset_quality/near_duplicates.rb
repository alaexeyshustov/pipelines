module Evaluation
  module DatasetQuality
    # Pairs of samples whose embeddings are at least +threshold+ similar (cosine). Pairs inside an already reported
    # exact-duplicate group are left out.
    module NearDuplicates
      THRESHOLD = 0.95

      def self.call(vectors:, exclude: [], threshold: THRESHOLD)
        groups = exclude.map(&:to_set)
        pairs = vectors.keys.sort.combination(2).filter_map do |pair|
          scored(pair, vectors, groups, threshold)
        end
        { pairs: } # : { pairs: Array[near_duplicate_pair] }
      end

      def self.scored(pair, vectors, groups, threshold)
        low, high = pair
        return if groups.any? { |group| group.include?(low) && group.include?(high) }

        similarity = Cosine.similarity(vectors.fetch(low), vectors.fetch(high)).round(4)
        { sample_ids: [ low, high ], similarity: } if similarity >= threshold # : near_duplicate_pair?
      end

      private_class_method :scored
    end
  end
end

module Evaluation
  module DatasetQuality
    # Mean pairwise cosine distance (1 - similarity) between sample embeddings: higher is more varied.
    module Diversity
      def self.call(vectors:)
        return { status: "insufficient", mean_distance: nil, samples: vectors.size } if vectors.size < 2

        distances = vectors.values.combination(2).map { |pair| 1 - Cosine.similarity(pair.fetch(0), pair.fetch(1)) }
        { status: "ok", mean_distance: (distances.sum / distances.size).clamp(0.0, 2.0).round(4), samples: vectors.size }
      end
    end
  end
end

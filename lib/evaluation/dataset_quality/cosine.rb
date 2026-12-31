module Evaluation
  module DatasetQuality
    # Cosine similarity of two plain vectors; 0.0 when either has no length.
    module Cosine
      def self.similarity(left, right)
        norm = Math.sqrt(left.sum { |x| x * x }) * Math.sqrt(right.sum { |x| x * x })
        return 0.0 if norm.zero?

        left.zip(right).sum { |a, b| a * b.to_f } / norm
      end
    end
  end
end

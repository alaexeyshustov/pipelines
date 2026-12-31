module Evaluation
  module DatasetQuality
    # How close each sample is to real traffic: its best cosine similarity to any production sample.
    module Realism
      LISTED = 5

      def self.call(vectors:, production_vectors:)
        return empty("insufficient") if vectors.empty?
        return empty("no_production") if production_vectors.empty?

        summary(vectors.transform_values { |vector| best_match(vector, production_vectors) })
      end

      def self.best_match(vector, production_vectors)
        production_vectors.each_value.map { |other| Cosine.similarity(vector, other) }.max.to_f
      end

      def self.summary(scores)
        { status: "ok", mean: (scores.values.sum / scores.size).round(4), min: scores.values.min.to_f.round(4).to_f,
          least_realistic: scores.sort_by { |id, score| [ score, id ] }.first(LISTED).map(&:first) }
      end

      def self.empty(status) = { status:, mean: nil, min: nil, least_realistic: [] }

      private_class_method :best_match, :summary, :empty
    end
  end
end

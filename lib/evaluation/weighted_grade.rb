module Evaluation
  # Mean of per-metric scores weighted by Metric#weight (experiment-level counterpart of ADR 0012's sample rule).
  # Nil scores, scores without a matching metric and metrics with a weight <= 0 are excluded.
  # Returns nil when nothing is gradeable (not 0.0: "no data" must not read as "worst").
  class WeightedGrade
    def self.call(scores:, metrics:)
      new(scores:, metrics:).call
    end

    def initialize(scores:, metrics:)
      @scores = scores
      @metrics = metrics
    end

    def call
      weighted = weighted_scores
      total = weighted.sum { |_, weight| weight }
      return if total.zero?

      weighted.sum { |score, weight| score * weight } / total
    end

    private

    def weighted_scores
      pairs = [] # : Array[[Float, Float]]
      @metrics.each do |metric|
        score = @scores[metric.name.to_s]
        weight = metric.weight.to_f
        pairs << [ score, weight ] if score && weight.positive?
      end
      pairs
    end
  end
end

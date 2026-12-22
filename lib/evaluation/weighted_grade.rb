module Evaluation
  # Returns nil rather than 0.0 when nothing is gradeable so "no data" does not read as "worst".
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

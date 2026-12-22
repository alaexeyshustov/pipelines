module Evaluation
  # Nearest-rank percentile so the result is always one of the observed values.
  class Percentile
    def self.call(values, p)
      raise ArgumentError, "percentile must be within 0..1, got #{p}" unless (0.0..1.0).cover?(p)
      return if values.empty?

      sorted = values.sort
      index = [ (p * sorted.size).ceil - 1, 0 ].max
      sorted.fetch(index)
    end
  end
end

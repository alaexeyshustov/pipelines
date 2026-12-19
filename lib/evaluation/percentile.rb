module Evaluation
  # Nearest-rank percentile: sorted[ceil(p * n) - 1], so the result is always one of the observed values.
  #
  #   Evaluation::Percentile.call([ 1, 2, 3, 4 ], 0.5)  # => 2
  class Percentile
    # values: integers (left untouched); p: 0.0..1.0. Returns nil for no values.
    def self.call(values, p)
      raise ArgumentError, "percentile must be within 0..1, got #{p}" unless (0.0..1.0).cover?(p)
      return if values.empty?

      sorted = values.sort
      index = [ (p * sorted.size).ceil - 1, 0 ].max
      sorted.fetch(index)
    end
  end
end

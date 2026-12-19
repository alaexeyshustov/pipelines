module Evaluation
  # Overall grade of one sample: mean of its metric grades weighted by Metric#weight (see WeightedGrade).
  # Unknown grades (nil score) and grades without a matching metric are excluded.
  # Returns nil when nothing is gradeable (not 0.0: "no data" must not read as "worst").
  class SampleGrade
    def self.call(grades:, metrics:)
      new(grades:, metrics:).call
    end

    def initialize(grades:, metrics:)
      @grades = grades
      @metrics = metrics
    end

    def call
      scores = @grades.to_h { |grade| [ grade.metric_name.to_s, grade.score ] }
      WeightedGrade.call(scores:, metrics: @metrics)
    end
  end
end

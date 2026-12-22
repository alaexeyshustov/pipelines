module Evaluation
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

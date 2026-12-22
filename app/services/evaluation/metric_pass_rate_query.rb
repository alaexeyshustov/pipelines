module Evaluation
  class MetricPassRateQuery
    Result = Data.define(:by_metric)

    def self.call(experiment:)
      new(experiment:).call
    end

    def initialize(experiment:)
      @experiment = experiment
    end

    def call
      name = Justification.arel_table[:metric_name]
      rows = EvaluationResult.joins(EvaluationResult.justification_join_source)
                             .where(experiment: @experiment).where.not(passed: nil)
                             .group(name).pluck(name, PassRateQuery::PASS_RATE)
      Result.new(by_metric: rows.to_h { |metric_name, rate| [ metric_name.to_s, Float(rate) ] })
    end
  end
end

module Evaluation
  # Latency and agent cost per experiment, from the per-sample measurements stored by the Sampler (duration_ms, cost).
  # Plain numbers: no thresholds and no pass/fail. One query per call, any number of experiments.
  #
  #   Evaluation::ExperimentMeasurementsQuery.call(experiment_ids: [1, 2]).by_experiment[1].p50_ms  # => 850
  #
  # Samples stored before measurements existed (no duration) are skipped. Latency is the nearest-rank p50 / p95 of
  # the measured durations. Cost sums the known sample costs; +cost_partial+ is true when some measured sample has no
  # price (a model without registry pricing), and +mean_cost+ averages over the priced samples only. This is the
  # agent's cost; the experiment's total LLM cost (incl. the judge) is ExperimentUsageQuery. Experiments without
  # measured samples map to EMPTY.
  class ExperimentMeasurementsQuery
    Measurements = Data.define(:p50_ms, :p95_ms, :total_cost, :mean_cost, :measured_count, :cost_partial)
    Result = Data.define(:by_experiment)

    EMPTY = Measurements.new(p50_ms: nil, p95_ms: nil, total_cost: nil, mean_cost: nil, measured_count: 0,
                             cost_partial: false).freeze

    def self.call(experiment_ids:)
      new(experiment_ids:).call
    end

    def initialize(experiment_ids:)
      @experiment_ids = Array(experiment_ids)
    end

    def call
      rows = Sample.where(experiment_id: @experiment_ids).where.not(duration_ms: nil)
                   .pluck(:experiment_id, :duration_ms, :cost) # : Array[[Integer, Integer, BigDecimal?]]
      measurements = rows.group_by(&:first).transform_values { |group| build(group) }
      Result.new(by_experiment: Hash.new(EMPTY).merge(measurements))
    end

    private

    def build(rows)
      durations = rows.pluck(1)
      costs = rows.pluck(2).compact
      total = costs.sum unless costs.empty?
      Measurements.new(
        p50_ms: Percentile.call(durations, 0.5), p95_ms: Percentile.call(durations, 0.95),
        total_cost: total, mean_cost: total && (total / costs.size),
        measured_count: rows.size, cost_partial: costs.size < rows.size
      )
    end
  end
end

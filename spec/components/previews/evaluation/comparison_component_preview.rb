module Evaluation
  class ComparisonComponentPreview < ViewComponent::Preview
    def default
      result = OpenStruct.new(
        metric_deltas: { "accuracy" => 0.025, "relevance" => -0.01, "coherence" => nil }
      )
      baseline = OpenStruct.new(name: "Experiment A")
      candidate = OpenStruct.new(name: "Experiment B")

      render(Evaluation::ComparisonComponent.new(
        result: result,
        baseline_experiment: baseline,
        candidate_experiment: candidate
      ))
    end

    def with_measurements
      measurements = Struct.new(:p50_ms, :p95_ms, :total_cost, :mean_cost, :measured_count, :cost_partial)
      result = OpenStruct.new(metric_deltas: { "accuracy" => 0.025 })
      render(Evaluation::ComparisonComponent.new(
        result: result,
        baseline_experiment: OpenStruct.new(name: "v1"),
        candidate_experiment: OpenStruct.new(name: "v2"),
        baseline_measurements: measurements.new(850, 1900, BigDecimal("0.04"), BigDecimal("0.02"), 2, false),
        candidate_measurements: measurements.new(1200, 2500, BigDecimal("0.06"), BigDecimal("0.03"), 2, true)
      ))
    end

    def all_wins
      result = OpenStruct.new(
        metric_deltas: { "accuracy" => 0.05, "relevance" => 0.032, "coherence" => 0.018 }
      )
      render(Evaluation::ComparisonComponent.new(
        result: result,
        baseline_experiment: OpenStruct.new(name: "v1"),
        candidate_experiment: OpenStruct.new(name: "v2")
      ))
    end
  end
end

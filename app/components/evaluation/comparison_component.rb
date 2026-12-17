module Evaluation
  class ComparisonComponent < ViewComponent::Base
    # baseline_measurements / candidate_measurements: Evaluation::ExperimentMeasurementsQuery::Measurements (nil: none).
    # Latency and agent cost are shown as plain numbers, without pass/fail colouring.
    def initialize(result:, baseline_experiment:, candidate_experiment:, baseline_measurements: nil, candidate_measurements: nil)
      @result = result
      @baseline_experiment = baseline_experiment
      @candidate_experiment = candidate_experiment
      @baseline_measurements = baseline_measurements
      @candidate_measurements = candidate_measurements
    end

    def metric_names
      @result.metric_deltas.keys.sort
    end

    def delta_class(delta)
      return "text-gray-400" if delta.nil?
      delta >= 0 ? "text-green-600 font-medium" : "text-red-600 font-medium"
    end

    def format_delta(delta)
      return "—" if delta.nil?

      ScoreFormatter.points(delta)
    end

    def format_score(score)
      ScoreFormatter.percent(score)
    end

    def baseline_latency = latency_label(@baseline_measurements)
    def candidate_latency = latency_label(@candidate_measurements)
    def baseline_agent_cost = agent_cost_label(@baseline_measurements)
    def candidate_agent_cost = agent_cost_label(@candidate_measurements)

    # Candidate p50 minus baseline p50, in ms; nil unless both experiments were measured.
    def latency_delta_label
      baseline = @baseline_measurements&.p50_ms
      candidate = @candidate_measurements&.p50_ms
      ScoreFormatter.latency_delta(baseline && candidate && (candidate - baseline))
    end

    private

    def latency_label(measurements)
      return ScoreFormatter::PLACEHOLDER unless measurements&.p50_ms

      "#{ScoreFormatter.latency(measurements.p50_ms)} / #{ScoreFormatter.latency(measurements.p95_ms)}"
    end

    def agent_cost_label(measurements)
      return ScoreFormatter::PLACEHOLDER unless measurements&.total_cost

      label = ScoreFormatter.cost(measurements.total_cost)
      measurements.cost_partial ? "#{label} (partial)" : label
    end
  end
end

module Evaluation
  class ExperimentDetailComponentPreview < ViewComponent::Preview
    def default
      render(Evaluation::ExperimentDetailComponent.new(experiment: experiment, metrics: [], sample_count: 0))
    end

    def with_measurements
      measurements = Evaluation::ExperimentMeasurementsQuery::Measurements.new(
        p50_ms: 850, p95_ms: 2400, total_cost: BigDecimal("0.04"), mean_cost: BigDecimal("0.02"),
        measured_count: 2, cost_partial: false
      )
      render(Evaluation::ExperimentDetailComponent.new(experiment: experiment, metrics: [], sample_count: 2,
                                                       measurements: measurements))
    end

    private

    def experiment
      dataset  = Evaluation::Dataset.new(id: 1, name: "Sample Dataset")
      prompt   = Evaluation::Prompt.new(id: 1, name: "ClassifyAgent", version: 2,
                                        system_prompt: "You are a classifier.",
                                        user_prompt: "Classify: {{input}}",
                                        output_schema: {})
      Evaluation::Experiment.new(id: 1, name: "Experiment #1", dataset: dataset, prompt: prompt)
    end
  end
end

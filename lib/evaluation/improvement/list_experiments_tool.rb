module Evaluation
  module Improvement
    class ListExperimentsTool < ::RubyLLM::Tool
      description "List all completed experiments for an agent ordered by date. Use this to understand the direction of past improvement attempts before generating a revision."

      parameter :prompt_name, type: :string, description: "Name of the agent whose experiment history to list.", required: true
      parameter :current_experiment_id, type: :integer, description: "ID of the current experiment to exclude from results.", required: true

      def name = "list_experiments"

      def execute(prompt_name:, current_experiment_id:)
        experiments = load_experiments(prompt_name, current_experiment_id).to_a # : Array[Evaluation::Experiment]
        return [] if experiments.empty?

        metrics = load_metrics(prompt_name)
        averages_by_experiment = EvaluationResult.per_metric_averages_by_experiment(experiments.map(&:id))

        experiments.map { |exp| format_experiment(exp, metrics, averages_by_experiment[exp.id] || {}) }
      end

      private

      def load_experiments(prompt_name, current_experiment_id)
        Experiment
          .completed_for_prompt_name(prompt_name)
          .where.not(id: current_experiment_id)
          .includes(:prompt).order(:created_at) # : Evaluation::Experiment::relation
      end

      def load_metrics(prompt_name)
        Metric.active_for_agent(prompt_name).to_a # : Array[Evaluation::Metric]
      end

      def format_experiment(experiment, metrics, averages)
        {
          experiment_id: experiment.id,
          date: experiment.created_at.to_date.to_s,
          prompt_version: experiment.prompt&.version || 0,
          per_metric_averages: averages,
          overall_average: (WeightedGrade.call(scores: averages, metrics:) || 0.0).round(2).to_f
        }
      end
    end
  end
end

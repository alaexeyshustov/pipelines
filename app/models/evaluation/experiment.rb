module Evaluation
  class Experiment < ApplicationRecord
    include AASM
    include SteepHacks

    self.table_name = "evaluation_experiments"

    belongs_to :dataset, class_name: "Evaluation::Dataset"
    belongs_to :prompt, class_name: "Evaluation::Prompt", optional: true
    has_many :samples, class_name: "Evaluation::Sample", dependent: :destroy
    has_many :evaluation_results, through: :samples, class_name: "Evaluation::EvaluationResult"

    validates :name, presence: true

    serialize :metadata, coder: JSON

    COMPLETION_THRESHOLD = 0.8

    aasm column: :status do
      state :pending, initial: true
      state :running
      state :completed
      state :failed

      event :start do
        transitions from: :pending, to: :running
      end

      event :complete do
        transitions from: :running, to: :completed, guard: :run_finished_above_threshold?
      end

      event :fail do
        transitions from: %i[pending running], to: :failed
      end
    end

    def agent_name
      prompt&.name
    end

    def runner_model
      meta = metadata || empty_object
      name = agent_name
      agent = name ? Orchestration::Agent.named(name) : nil
      meta["pipeline_model"].presence || agent&.model.presence # : String?
    end

    def self.completed_for_prompt_name(name) = joins(:prompt).where(status: :completed, evaluation_prompts: { name: name })

    def self.sibling_for_prompt_name(name, excluding_id:) = joins(:prompt).where(evaluation_prompts: { name: name }).where.not(id: excluding_id)

    def newer_experiment
      current_prompt = prompt
      return unless current_prompt

      Experiment
        .joins(:prompt)
        .where(evaluation_prompts: { name: current_prompt.name })
        .where("evaluation_experiments.id > ?", id)
        .order(id: :desc)
        .includes(:prompt)
        .first
    end

    def per_metric_averages
      EvaluationResult.per_metric_averages(self)
    end

    # The samples this run was started on (recorded in dataset_sample_ids), including ones retired since.
    def run_dataset_samples
      dataset.dataset_samples.where(id: dataset_sample_ids).order(:id)
    end

    private

    def run_finished_above_threshold?
      pending_samples_count.zero? && samples.count >= dataset_sample_ids.size * COMPLETION_THRESHOLD
    end
  end
end

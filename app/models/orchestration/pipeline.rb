module Orchestration
  class Pipeline < ApplicationRecord
    self.table_name = "orchestration_pipelines"

    # Runs go before steps: a step that single-step runs target cannot be destroyed while they exist.
    has_many :pipeline_runs, class_name: "Orchestration::PipelineRun", dependent: :destroy
    has_many :steps, -> { order(:position) }, class_name: "Orchestration::Step", dependent: :destroy, inverse_of: :pipeline

    validates :name, presence: true
    validate :cron_expression_parseable, if: -> { cron_expression.present? }

    scope :with_step_counts, -> {
      left_joins(:steps)
        .select("orchestration_pipelines.*, COUNT(orchestration_steps.id) AS step_count")
        .group("orchestration_pipelines.id")
        .order("orchestration_pipelines.name")
    }

    def latest_run
      pipeline_runs.recent_first.first
    end

    def run_in_progress?
      pipeline_runs.blocking.exists?
    end

    def enabled_steps
      steps.where(enabled: true) # : Step::relation
    end

    def steps_with_actions
      steps.includes(step_actions: { action: :agent }) # : Step::relation
    end

    # Ids of the enabled steps that can start on their own: the first one always, any other once the previous enabled
    # step completed in the latest run's source chain.
    def startable_step_ids
      enabled = enabled_steps.includes(:step_actions).to_a
      latest = latest_run
      return enabled.first(1).map(&:id) unless latest

      startable_after_completed(enabled, completed_step_action_ids(latest.source_chain))
    end

    def startable_step?(step)
      startable_step_ids.include?(step.id)
    end

    def first_enabled_step?(step)
      steps.detect(&:enabled?)&.id == step.id
    end

    # Whether a run started on +step+ (a full run without one) takes the initial input: only the first enabled step does.
    def asks_initial_input?(step = nil)
      initial_input_schema.present? && (step.nil? || first_enabled_step?(step))
    end

    def next_run_at(from: Time.current)
      return nil if cron_expression.blank?
      cron = Fugit::Cron.parse(cron_expression)
      return nil unless cron
      cron.next_time(from).to_t
    end

    private

    def startable_after_completed(steps, done)
      startable = true
      steps.filter_map do |step|
        id = step.id if startable
        startable &&= completed?(step, done)
        id
      end
    end

    def completed?(step, done_step_action_ids)
      step.step_actions.all? { |step_action| done_step_action_ids.include?(step_action.id) }
    end

    def completed_step_action_ids(runs)
      ActionRun.where(pipeline_run_id: runs.map(&:id), status: "completed").pluck(:step_action_id).to_set
    end

    def cron_expression_parseable
      errors.add(:cron_expression, "is not a valid cron expression") unless Fugit::Cron.parse(cron_expression)
    end
  end
end

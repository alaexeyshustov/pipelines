module Orchestration
  # The ActionRuns of a pipeline run (PipelineRunner, ActionExecutor).
  module ActionRunRepository
    RESET_ATTRIBUTES = {
      status: "pending", output: nil, error: nil, error_details: nil, chat_id: nil, agent_snapshot: nil,
      started_at: nil, finished_at: nil
    }.freeze

    def self.create_pending(pipeline_run, step_action)
      input = {} # : json_object
      pipeline_run.action_runs.create!(step_action:, status: "pending", input:)
    end

    # Puts a run back to pending and empty in place, for a resumed pipeline run to execute it again.
    def self.reset(action_run)
      input = {} # : json_object
      action_run.update!(**RESET_ATTRIBUTES, input:)
    end

    # The same runs, in the same order, with fresh status and output and their step actions loaded, in one query.
    def self.reload_all(action_runs)
      fresh = ActionRun.where(id: action_runs.map(&:id)).includes(:step_action).index_by(&:id)
      action_runs.map { |action_run| fresh.fetch(action_run.id) }
    end

    def self.assign_input(action_run, input) = action_run.update!(input:)

    def self.mark_running(action_run) = action_run.update!(status: "running", started_at: Time.current)

    def self.mark_completed(action_run, output)
      action_run.update!(status: "completed", output:, error: nil, error_details: nil, finished_at: Time.current)
    end

    def self.mark_failed(action_run, error, details: nil)
      action_run.update!(status: "failed", error:, error_details: details, finished_at: Time.current)
    end

    # Fails the pending and running action runs of the pipeline runs with +pipeline_run_ids+; returns how many.
    def self.fail_active(pipeline_run_ids, error, finished_at: Time.current)
      ActionRun.active.where(pipeline_run_id: pipeline_run_ids).update_all(
        status: "failed", error:, finished_at:, updated_at: finished_at
      )
    end

    # The outputs of the run's completed action runs by the output key of their step action, in one query.
    def self.completed_outputs(pipeline_run) = completed_outputs_by_run([ pipeline_run ]).first

    # completed_outputs of each of +pipeline_runs+, in their order, for all of them in one query.
    def self.completed_outputs_by_run(pipeline_runs)
      rows = ActionRun.where(pipeline_run_id: pipeline_runs.map(&:id), status: "completed").order(:id).joins(:step_action)
                      .pluck(:pipeline_run_id, "orchestration_step_actions.output_key", "orchestration_action_runs.output")
      by_run = rows.group_by(&:first)
      pipeline_runs.map do |run|
        by_run.fetch(run.id) { Array.new }.to_h { |_, output_key, output| [ output_key, output || {} ] }
      end
    end

    # Records the agent's chat and configuration before it runs, without validations or callbacks.
    def self.record_agent(action_run, chat_id:, agent_snapshot:) = action_run.update_columns(chat_id:, agent_snapshot:)
  end
end

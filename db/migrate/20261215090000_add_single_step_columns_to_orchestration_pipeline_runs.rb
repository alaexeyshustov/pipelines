# GH #179: a run that targets one step (target_step_id) and the run whose outputs it continues from
# (source_pipeline_run_id). Destroying a source run keeps the runs that point to it; a step with targeted runs
# cannot be deleted. This table has no FTS triggers, so a plain add_reference is safe.
class AddSingleStepColumnsToOrchestrationPipelineRuns < ActiveRecord::Migration[8.1]
  def change
    add_reference :orchestration_pipeline_runs, :target_step,
                  foreign_key: { to_table: :orchestration_steps, on_delete: :restrict }
    add_reference :orchestration_pipeline_runs, :source_pipeline_run,
                  foreign_key: { to_table: :orchestration_pipeline_runs, on_delete: :nullify }
  end
end

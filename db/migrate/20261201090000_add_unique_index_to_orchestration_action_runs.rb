# GH #185: resuming a run reuses its ActionRun per (pipeline_run, step_action), so the pair must be unique. Duplicates
# left by earlier re-executions are collapsed first: the newest completed row wins, else the newest row. The pair index
# also serves lookups by pipeline_run_id, which makes the single-column index redundant.
class AddUniqueIndexToOrchestrationActionRuns < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      DELETE FROM orchestration_action_runs WHERE id IN (
        SELECT id FROM (
          SELECT id, ROW_NUMBER() OVER (
            PARTITION BY pipeline_run_id, step_action_id
            ORDER BY (status = 'completed') DESC, created_at DESC, id DESC
          ) AS position
          FROM orchestration_action_runs
        ) WHERE position > 1
      )
    SQL
    remove_index :orchestration_action_runs, :pipeline_run_id
    add_index :orchestration_action_runs, %i[pipeline_run_id step_action_id], unique: true
  end

  # The rows deleted by +up+ are not restored.
  def down
    remove_index :orchestration_action_runs, %i[pipeline_run_id step_action_id]
    add_index :orchestration_action_runs, :pipeline_run_id
  end
end

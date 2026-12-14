# GH #185: the token of the worker that owns a run (PipelineRun.claim). Only the owner's writes land (owned_update), so
# a worker that was taken over cannot overwrite the new owner's status. This table has no FTS triggers, so a plain
# add_column is safe.
class AddClaimTokenToOrchestrationPipelineRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :orchestration_pipeline_runs, :claim_token, :string
  end
end

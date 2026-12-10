module Orchestration
  # The status and heartbeat writes of a PipelineRun (PipelineRunner, Heartbeat).
  module PipelineRunRepository
    def self.mark_running(run) = run.update!(status: "running", started_at: Time.current, heartbeat_at: Time.current)

    def self.mark_completed(run) = run.update!(status: "completed", finished_at: Time.current)

    def self.mark_failed(run, error) = run.update!(status: "failed", error:, finished_at: Time.current)

    # Stamps +heartbeat_at+ alone, without validations or callbacks.
    def self.beat(run) = run.update_columns(heartbeat_at: Time.current)
  end
end

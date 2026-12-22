module Orchestration
  module PipelineRunRepository
    def self.claim(run) = PipelineRun.claim(run.id)

    def self.reload(run) = run.reload

    def self.mark_completed(run, token) = run.owned_update(token, status: "completed", finished_at: Time.current)

    def self.mark_failed(run, token, error) = run.owned_update(token, status: "failed", error:, finished_at: Time.current)

    def self.beat(run, token) = run.owned_update(token, heartbeat_at: Time.current)

    # Wrap in a transaction so the ids read match the rows updated.
    def self.fail_abandoned(error: PipelineRun::ABANDONED_ERROR, older_than: PipelineRun::ABANDONED_AFTER, now: Time.current)
      ApplicationRepository.transaction { PipelineRun.fail_abandoned(error:, older_than:, now:) } || 0
    end
  end
end

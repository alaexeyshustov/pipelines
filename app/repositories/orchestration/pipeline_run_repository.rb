module Orchestration
  # The claim, status and heartbeat writes of a PipelineRun (PipelineRunner, Heartbeat). Every write after the claim
  # is owned: it applies only while +token+ still holds the run and returns false once another worker took it over.
  module PipelineRunRepository
    # Takes the run for one worker (PipelineRun.claim) and returns its token, or nil when the run is not claimable.
    def self.claim(run) = PipelineRun.claim(run.id)

    def self.reload(run) = run.reload

    def self.mark_completed(run, token) = run.owned_update(token, status: "completed", finished_at: Time.current)

    def self.mark_failed(run, token, error) = run.owned_update(token, status: "failed", error:, finished_at: Time.current)

    def self.beat(run, token) = run.owned_update(token, heartbeat_at: Time.current)

    # Fails the runs abandoned for over +older_than+ and their active action runs (PipelineRun.fail_abandoned); returns
    # how many runs it failed. One transaction, so the ids it reads are the rows it writes.
    def self.fail_abandoned(error: PipelineRun::ABANDONED_ERROR, older_than: PipelineRun::ABANDONED_AFTER, now: Time.current)
      ApplicationRepository.transaction { PipelineRun.fail_abandoned(error:, older_than:, now:) } || 0
    end
  end
end

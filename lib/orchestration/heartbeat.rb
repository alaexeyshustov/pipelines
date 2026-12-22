module Orchestration
  # Stamps the run as alive so PipelineRun.blocking can distinguish a long run from a dead worker.
  module Heartbeat
    INTERVAL = 1.minute

    # Skips silently if the claim token changed: raising here would be swallowed by ActionExecutor,
    # and PipelineRunner detects takeover at the next step boundary.
    def self.beat
      run = Current.pipeline_run
      return unless run

      last = run.heartbeat_at
      return if last && last > INTERVAL.ago # steep:ignore

      PipelineRunRepository.beat(run, run.claim_token)
    end
  end
end

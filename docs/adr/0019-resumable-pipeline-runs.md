# ADR 0019: Resumable pipeline runs

## Status
Accepted (GH #185)

## Context
A run whose worker died stayed `running` until it went stale, and could only be restarted from scratch: `PipelineRunner` always began at step 1 and inserted new `ActionRun`s. Nothing stopped a re-enqueued job from re-running a completed run, or two workers from processing one run.

## Decision
- **Claim and token instead of `limits_concurrency`.** `PipelineRun.claim` is one conditional `UPDATE` (pending, or stale and running; no other blocking run of the pipeline) that stores a random `claim_token`. Later writes are conditioned on the token (`#owned_update`), so a worker that was taken over cannot overwrite the new owner. Solid Queue's `limits_concurrency` was rejected: its semaphore expires after a fixed duration that is shorter than a pipeline's runtime, so it would let a second job in while the first is still running, and it knows nothing about stale heartbeats or the UI resume.
- **Match by `step_action_id` on a changed definition.** A resume never refuses because the pipeline changed. It runs the current enabled steps; completed `ActionRun`s are reused, new step actions run, disabled steps are skipped, and a mapping to a missing output fails through `InputMappingResolver::UnknownOutputKey`.
- **Reset in place.** Non-completed `ActionRun`s keep their row and are reset, which the unique `(pipeline_run_id, step_action_id)` index enforces. Uniqueness is not a model validation (it would be an N+1 per row).

## Consequences
- A superseded worker may finish its in-flight action and overwrite the reset row; it needs one item longer than `STALE_AFTER` (10 minutes).
- A graceful shutdown re-queues the job and the run resumes after the retry wait; a hard crash needs the UI "Resume".
- The migration deletes duplicate `ActionRun`s per pair (keeping the newest completed, else the newest); `down` does not restore them.

## Amendment (GH #184): failing runs whose job dies
- **Two stages.** A run idle for `STALE_AFTER` (10 minutes) stops blocking and can be claimed or resumed. A run idle for `ABANDONED_AFTER` (1 hour, well above twice `STALE_AFTER`) is failed by `Orchestration::FailAbandonedRunsJob` (production, every 15 minutes) through `PipelineRunRepository.fail_abandoned`. The sweep is one transaction: it reads the ids and writes the runs and their pending/running `ActionRun`s, so a concurrent resume cannot slip in between.
- **Runner rescue.** An error that escapes a claimed run fails the run and its active `ActionRun`s at once (`"Class: message"`) and is re-raised, but only while the worker still owns the claim. `Superseded` and errors before the claim (`Busy`, a failing claim) are not rescued. `Async::Helpers.with_semaphore` stops the remaining sibling tasks once the raising task is waited on (tasks are awaited in order, so an earlier slow task delays this), so no `running` `ActionRun` is left behind.
- **Late jobs.** A swept run that never started (`pending`) is terminal; a late job finds it finished and does nothing. `Superseded` still applies only to a worker that had already claimed the run. A swept run stays resumable.
- **Sweep vs. late claim.** A claim that wins just before the sweep reads the ids writes a fresh heartbeat, so the run is no longer abandoned; one that comes after finds a failed run and is a no-op.
- **`finished_at`.** A swept run finishes at its last sign of life (`COALESCE(heartbeat_at, started_at, created_at)`), its `ActionRun`s at the sweep time.
- **Accepted gap.** `ActionExecutor` does not check the claim token, so a live worker stuck on one item for over 1 hour without a heartbeat can write `completed` over an `ActionRun` the sweep already failed. This is the gap above, now with a 1 hour threshold.

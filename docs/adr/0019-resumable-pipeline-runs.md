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

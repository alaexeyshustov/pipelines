# ADR 0019: Resumable pipeline runs and abandoned-run sweep

## Status
Accepted (GH #185; amended by GH #184).

## Context
A dead worker left its `PipelineRun` stuck `running` until stale, and restarting re-ran from step 1 with new `ActionRun`s. Re-enqueued jobs could also collide with active or completed runs.

## Decision
- **Conditional claim + `claim_token` (over `limits_concurrency`):** `PipelineRun.claim` atomically claims a `pending` or stale `running` run (when no other blocking run exists) with a random `claim_token`; subsequent writes check the token (`#owned_update`). Solid Queue `limits_concurrency` was rejected because its fixed expiry is shorter than pipeline runtimes and unaware of heartbeats or UI resume.
- **Match by `step_action_id` & reset in place:** Resumes run the current enabled steps, reusing completed `ActionRun`s and resetting incomplete ones in place (enforced by unique `(pipeline_run_id, step_action_id)` index rather than an N+1 model validation). Missing mapped outputs fail via `InputMappingResolver::UnknownOutputKey`.
- **Two-stage failure (GH #184):** Idle runs stop blocking after `STALE_AFTER` (10m) and are failed after `ABANDONED_AFTER` (1h — exceeds `2 * (STALE_AFTER + 1.minute) * 1.15` so jittered `Busy` retries finish before sweeping) by `Orchestration::FailAbandonedRunsJob` (every 15m in prod) via `PipelineRunRepository.fail_abandoned`. Never-started `pending` runs are intentionally included to catch pre-claim crashes (a late job sees a terminal run and exits). `fail_abandoned` collects `ids = abandoned.ids` and runs two `update_all`s inside `ApplicationRepository.transaction` (SQLite `BEGIN IMMEDIATE` prevents concurrent resume races and clears AR's query cache without raw SQL or repo-to-repo calls). Swept runs set `finished_at = COALESCE(heartbeat_at, started_at, created_at)` and remain resumable.
- **Runner rescue:** Unhandled errors escaping a claimed run fail the run and its active `ActionRun`s (`"Class: message"`) while still holding the claim, then re-raise (`Busy`/`Superseded` excluded). `Async::Helpers.with_semaphore` stops sibling tasks in `ensure`.

## Consequences
- Graceful shutdowns re-queue and resume automatically; hard crashes resume via UI or wait for sweep.
- Accepted gap: `ActionExecutor` does not re-check `claim_token`, so a single item stuck >1h without a heartbeat can overwrite a swept/reset `ActionRun`.

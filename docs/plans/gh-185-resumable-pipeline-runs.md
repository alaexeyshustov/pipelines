# Plan: resumable pipeline runs (GH #185)

**Status:** implemented

## Decisions

- Changed definition: match `ActionRun`s by `step_action_id`, never refuse; resume runs the current enabled steps (see ADR 0019).
- Concurrency: atomic claim on `PipelineRun` plus `claim_token` (no `limits_concurrency`). `PipelineRun.claim`, `#owned_update`, `#resume`; scopes `stale`, `blocking`, `resumable`, `claimable` share one SQL expression.
- `Orchestration::StepActionRuns` (extracted from the runner): one preload, keep completed, reset the rest in place, create missing.
- `PipelineRunner`: claim first; `Busy` / `Superseded`; token-conditioned beats and final status. `Heartbeat` skips silently on a token mismatch.
- `PipelineRunJob`: retry `Busy` after `STALE_AFTER + 1.minute` (3 attempts, then log and drop), discard `Superseded`.
- UI: `POST .../pipeline_runs/:id/resume`, a Resume button (with confirmation for a stale running run). No form object.

## Requirement map

| Acceptance criterion | Step |
|---|---|
| Completed `ActionRun`s skipped, outputs and `_initial` reused | 3, 4 |
| Running/failed reset in place, no duplicates | 1, 3 |
| UI resume for failed and stale runs, refused when active | 2, 5 |
| Re-enqueued job does not duplicate work; completed is a no-op | 4 |
| Two jobs cannot process one run | 2, 4 |
| Specs for resume mid-step, partial parallel failure | specs |

## Steps

1. Migrations: unique index on `(pipeline_run_id, step_action_id)` (dedupes first), `claim_token` column; `db/structure.sql`.
2. `PipelineRun` model: scopes, predicates, `claim`, `owned_update`, `resume`.
3. `StepActionRuns`.
4. `PipelineRunner`, `Heartbeat`, `PipelineRunJob`.
5. Route, controller action, Resume button.
6. Docs (`schemas.md`, `orchestration.md`, ADR 0019), RBS.

## Checks

`COVERAGE=true bundle exec rspec` (system specs need a browser), `rubocop`, `archspec reflect` and `check --check-todo`, `rbs validate`, `steep check`, `rbs_audit coverage --threshold=90`, `rigor check`, `brakeman`, `.sandbox/test/*_test.rb`.

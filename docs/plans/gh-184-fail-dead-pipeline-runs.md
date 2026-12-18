# Plan: fail pipeline runs whose job dies (GH #184)

Status: planned (architect-reviewed) | Branch: `fix/gh-184-jobs-update-pipeline-run-state-when-the-job-fails`

The issue body holds the design. This file records corrections to it and the decisions taken.

## Decisions

- `PipelineRun.fail_abandoned(error:, older_than:, now:)` lives on the model, following the `PipelineRun.claim` precedent. `PipelineRunRepository.fail_abandoned` is a delegate that owns the `ApplicationRepository.transaction`:
  ```ruby
  ids = abandoned(older_than).ids
  where(id: ids).update_all(["status = 'failed', claim_token = NULL, error = ?, finished_at = #{LAST_SIGN_OF_LIFE_SQL}, updated_at = ?", error, now])
  ActionRun.active.where(pipeline_run_id: ids).update_all(status: "failed", error:, finished_at: now, updated_at: now)
  ```
  It returns `ids.size`. There is no raw `exec_query`, no `RETURNING`, no manual `clear_query_cache`, and no `_DBConnection` changes. `update_all` clears the query cache itself and the sweep takes a constant number of queries.
- `scope :abandoned, ->(older_than = ABANDONED_AFTER) { in_progress.where("#{LAST_SIGN_OF_LIFE_SQL} < ?", older_than.ago) }`, the same shape as `stale`. **No exclusion for never-started pending runs.** A pre-claim failure leaves exactly such a run, and it must be swept. A queued run swept wrongly is harmless: its late job finds a terminal run, `skip_unclaimed` is a no-op, and the run stays resumable.
- `ActionRun::ACTIVE_STATUSES` and `scope :active` are added to `ActionRun`.
- `ActionRunRepository.fail_active(pipeline_run_ids, error, finished_at: Time.current) -> Integer` is the runner's writer: `ActionRun.active.where(pipeline_run_id: ids).update_all(...)`. The sweep writes through the same `ActionRun.active` scope, so no repository calls another repository.
- Swept run `finished_at` = `COALESCE(heartbeat_at, started_at, created_at)`. Its `ActionRun`s get the sweep time.
- Error messages: the runner uses `"#{e.class}: #{e.message}"`, or `e.class.name` when blank. `PipelineRun::ABANDONED_ERROR` is built from `ABANDONED_AFTER` (e.g. `"Abandoned: no sign of life for over #{ABANDONED_AFTER.inspect}"`). `error:` defaults to it.
- Job: `Orchestration::FailAbandonedRunsJob` in `app/jobs/orchestration/`, thin, logs only when count > 0.
- Schedule: every 15 minutes, **production only** in `config/recurring.yml`, like every other recurring job. No development entry.
- Unchanged: `handle_step_failure`, `PipelineRunJob`, `SchedulerJob`, `STALE_AFTER`. Pre-claim errors stay outside the rescue.

## Steps

Each step is red specs first, then code.

### 1. Domain
- `app/models/orchestration/pipeline_run.rb`: `ABANDONED_AFTER = 1.hour`, `ABANDONED_ERROR`, `scope :abandoned`, `self.fail_abandoned`.
- `app/models/orchestration/action_run.rb`: `ACTIVE_STATUSES`, `scope :active`.
- RBS: `sig/app/models/orchestration/pipeline_run.rbs` (constants, scope also in the relation block next to `stale`, `fail_abandoned`), `sig/app/models/orchestration/action_run.rbs`.
- Specs:
  - `abandoned` includes active runs idle >1h via each fallback (`heartbeat_at`, `started_at`, `created_at`), including never-started pending runs.
  - It excludes runs at 5m and 30m, terminal runs, and the exact boundary (`travel_to`).
  - Guard: `ABANDONED_AFTER > 2 * (STALE_AFTER + 1.minute) * 1.15`.
  - `fail_abandoned` sets `failed`, `claim_token: nil`, `error`, `finished_at`; fails only the swept runs' active `ActionRun`s; leaves runs `resumable?`; returns the count.
  - After a cached read inside `ActiveRecord::Base.cache {}`, a re-read sees `failed`.
  - Constant query count over many runs (Prosopite-clean).

### 2. Persistence
- `app/repositories/orchestration/pipeline_run_repository.rb`: `fail_abandoned` inside `ApplicationRepository.transaction`, delegating to the model.
- `app/repositories/orchestration/action_run_repository.rb`: `fail_active`.
- RBS for both.
- Specs: `fail_active` touches only active rows of the given runs, leaves `completed` and already-`failed` rows alone, and returns the count. The repository sweep rolls back the run updates if the `ActionRun` write raises. One spec shows the sweep's read-then-update is atomic: SQLite opens the transaction with `BEGIN IMMEDIATE`, so a concurrent resume cannot slip between the id read and the update.

### 3. `Async::Helpers.with_semaphore`
- `lib/async/helpers.rb`: `ensure tasks&.each(&:stop)` inside the `Sync` block (≤ 6 lines).
- Specs (`spec/lib/async/helpers_spec.rb`): one task raises while a sibling waits on an `Async::Condition` that is never signalled. The error re-raises and the sibling was stopped. Cover top-level and nested-in-`Sync` (`emails_fetcher`) calls. No `sleep` (`App/NoSleepInSpecs`).

### 4. `PipelineRunner`
- `lib/orchestration/pipeline_runner.rb`: post-claim body moves to private `run_claimed`. `rescue Superseded => raise`, then `rescue StandardError`. `fail_owned_run` runs `mark_failed` and, only if truthy, `fail_active([id], msg)` inside `ApplicationRepository.transaction`. It logs `ApplicationRepository::Error` as a warning, then the original error is re-raised.
- RBS: `sig/lib/orchestration/pipeline_runner.rbs`.
- Specs (`spec/lib/orchestration/pipeline_runner_spec.rb`):
  - (a) the run fails with `"RuntimeError: boom"`, active `ActionRun`s fail, `completed` ones are kept, and the error re-raises;
  - (b) a blank message records the class name;
  - (c) `Superseded` mutates nothing;
  - (d) after a takeover, the new owner's rows are untouched;
  - (e) a secondary DB error is logged and the original error is still raised;
  - (f) pre-claim `Busy` and a failing `claim` are not rescued;
  - (g) a parallel step with an escaping action leaves no `running` `ActionRun`.

### 5. Job and schedule
- `app/jobs/orchestration/fail_abandoned_runs_job.rb`, `sig/app/jobs/orchestration/fail_abandoned_runs_job.rbs`.
- `config/recurring.yml`: production entry, every 15 minutes.
- Specs: `spec/jobs/orchestration/fail_abandoned_runs_job_spec.rb` (fails abandoned, ignores fresh, logs only when count > 0). A recurring-config spec checks class and schedule in production.
- Regenerate facts: `bundle exec archspec reflect --environment test` and commit `archspec_facts/rails.yml`.

### 6. Docs
- `docs/adr/0019-resumable-pipeline-runs.md`: amendment covering:
  - the two-stage lifecycle;
  - the runner rescue;
  - a late job finds a swept pending run terminal and does nothing, while `Superseded` applies only to a worker that had already claimed the run;
  - the sweep-vs-late-claim race;
  - the `finished_at` choice;
  - an accepted gap: `ActionExecutor` doesn't check the claim token, so a live worker stuck on one item for over 1h without a heartbeat can write `completed` over an `ActionRun` the sweep already failed (the gap ADR 0019 already accepts, now with a 1h threshold).
- `docs/orchestration.md`: replace the "After a hard crash..." text (~line 60) and extend "Stale runs".

## Checks

- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop`; `bundle exec archspec check --check-todo`
- `bundle exec archspec reflect --environment test`
- `bundle exec rbs -r optparse validate`; `bundle exec steep check`; `bundle exec bin/rbs_audit coverage --threshold=90`
- `bundle exec rigor check`
- `bundle exec brakeman --no-pager`
- Not affected: bundle-audit, `.sandbox/test`, pnpm.

## Known out-of-scope drift

`sig/app/jobs/pipeline_run_job.rbs` declares private methods the class doesn't have. Leave it unless the RBS audit complains.

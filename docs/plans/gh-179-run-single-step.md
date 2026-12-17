# Plan: run a single pipeline step (GH #179)

**Status:** planned | **Branch:** `feat/gh-179-pipeline-option-to-run-a-single-step` | Architecture: [gh-179-architecture.html](gh-179-architecture.html)

## Decisions

- **Rule:** the first enabled step can always start (resets the context: the new run has no source run and becomes a chain root). Any other step can start only if the previous enabled step completed in the latest run's chain.
- **Marker:** nullable `target_step_id` (FK restrict) and `source_pipeline_run_id` (self-FK, nullify) on `orchestration_pipeline_runs`. `triggered_by` stays `manual`.
- **Upstream outputs:** `Orchestration::UpstreamOutputs` merges completed outputs along the source chain, oldest to newest.
- **Blocking:** single-step and full runs block each other (existing logic, unchanged). **Scope:** "this step only".
- **Scheduler:** `SchedulerJob` reads only full runs (`.full`).
- **Startable:** every step action of the previous enabled step has a `completed` `ActionRun` somewhere in `latest_run.source_chain`.
- **`_initial` for a non-first step:** the form copies `initial_input` from the oldest run of the source chain.
- **Initial input for the first step (answer 1 = b):** "Run this step" on the first step opens the same input dialog as "Run now" when the pipeline has an `initial_input_schema`; otherwise it runs directly.
- **Deleting runs (answer 2):** unfinished runs can be deleted from the UI, so a step with targeted runs can be cleaned up. The `target_step_id` FK stays restrict.
  - Deletable: a run that is not in progress and is not a completed full run (failed, cancelled, or a single-step run). Assumption, confirm.
  - Deleting a run nullifies `source_pipeline_run_id` on runs that point to it. Startable status is recomputed, so later steps may become disabled.
- **No N+1:** `StepsListComponent` calls `@pipeline.startable_step_ids` once and passes a boolean to each `StepComponent`.
- **Association order in `Pipeline`:** `has_many :pipeline_runs` before `has_many :steps`.
- **Resume:** works through the existing `resume`; the runner re-reads `target_step`.

## Requirement map

| Acceptance criterion | Step |
|---|---|
| "Run this step" for each enabled step | 5 |
| Upstream inputs from earlier outputs; refused with a clear message when missing | 2, 4 |
| Stored as a single-step `PipelineRun` with its target step, visible in history | 1, 4, 5 |
| `SchedulerJob` ignores single-step runs | 3 |
| Runner runs a subset without changing full runs | 3 |
| Specs for the runner and the UI trigger | 3, 5 |

## Steps (red specs first in each)

### 1. Schema and domain (`app/models`)
- Migration: `target_step_id` (FK to `orchestration_steps`, restrict, indexed); `source_pipeline_run_id` (self-FK, `on_delete: :nullify`, indexed). Update `db/structure.sql`.
- `pipeline_run.rb`: `belongs_to :target_step, optional`, `belongs_to :source_run, optional`, scopes `full` / `single_step`, `single_step?`, `source_chain` (oldest to newest, includes self), `deletable?`.
- `pipeline.rb`: reorder associations; `startable_step_ids`, `startable_step?`.
- `step.rb`: `has_many :targeted_runs, dependent: :restrict_with_error`.
- Sigs under `sig/app/models/orchestration/`.
- Specs: `pipeline_run_spec` (scopes, `source_chain`, `deletable?`), `pipeline_spec` (`startable_step?`: first always; next after a full run failed at step 3; reset by a new first-step run; disabled previous step skipped; no runs; destroying a pipeline with single-step runs works), `step_spec` (restrict).

### 2. Persistence and upstream outputs
- `ActionRunRepository.completed_outputs(run)`: `{output_key => output}` for completed runs, one query.
- New `lib/orchestration/upstream_outputs.rb`: walks `source_chain`, merges oldest to newest.
- Specs: repository spec; `upstream_outputs_spec` (newer overrides older, failed and pending left out, nil source gives `{}`).

### 3. Runner and scheduler
- `pipeline_runner.rb`: `steps_to_run` (target step only, else enabled steps); `previous_outputs` = initial outputs merged with `UpstreamOutputs.for(source_run)`.
- `scheduler_job.rb`: `load_latest_finished_times` reads `PipelineRun.full`.
- Specs: runner (only target `ActionRun`s created, input from the source chain, existing full-run examples unchanged, resume of a failed single-step run); scheduler (a recent single-step run doesn't delay a due run).

### 4. Form and controllers
- `pipeline_run_form.rb`: `target_step:`; validations `target_step_enabled`, `target_step_startable` ("Run step X first."), input preflight via `InputMappingResolver` dry run ("Step X needs output Y ..."); sets `source_run` and copies `initial_input` for non-first steps; for the first step, validates the `initial_input` supplied by the dialog.
- `pipelines_controller.rb#run`: optional `step_id` via `@pipeline.steps.find` (other pipeline gives 404), plus `initial_input` params from the dialog. No new route.
- `steps_controller.rb#destroy`: show the restrict error as an alert.
- Run deletion: a `destroy` action for runs (route, controller, repository call) allowed only when `deletable?`, otherwise an alert. Check for an existing runs destroy first.
- Specs: form (each refusal and message, source and initial-input assignment, first step has no source); requests (`POST run step_id=` enqueues `PipelineRunJob`, refusal redirects with alert, 404 for another pipeline's step, delete step with targeted runs shows alert, delete unfinished run succeeds, delete completed full run refused).

### 5. UI
- `steps_list_component`: passes `startable:`.
- `step_component`: "Run this step" button for enabled steps. For the first step with an `initial_input_schema` it opens the "Run now" input dialog (reuse the existing Stimulus controller/partial). Disabled with a title hint when not startable or a run is in progress.
- `steps_run_list_component` / `step_run_component`: other steps of a single-step run show "not in this run"; `available_outputs` seeded from `UpstreamOutputs`.
- `run_detail_card_component`: target step and source run link.
- Run history views (`pipeline_runs/index`, `all_pipeline_runs/index`): "Scope" column ("Full" or step name) and a Delete button for deletable runs. Preload `target_step`.
- Sigs under `sig/app/components/orchestration/`.
- Specs: component specs (button states, dialog trigger on the first step, "not in this run", detail card); system spec: full run, then "Run this step" on step 2, then the run appears in history; delete an unfinished run.

### 6. Docs and facts
- `docs/adr/0021-single-step-pipeline-runs.md`; `docs/schemas.md`; `docs/orchestration.md`; `bundle exec archspec reflect` and commit `archspec_facts/`.

## Checks

- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop`, `bundle exec archspec check --check-todo`
- `bundle exec rbs -r optparse validate`, `bundle exec steep check`, `bundle exec bin/rbs_audit coverage --threshold=90`
- `bundle exec rigor check`
- `bundle exec brakeman --no-pager`
- `for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done`
- JS: `pnpm lint` and `pnpm format:check` only if the dialog needs JS changes.

## Open assumption

- "Runs where not all the steps finished" is read as: not in progress and not a completed full run, so single-step runs are deletable too.

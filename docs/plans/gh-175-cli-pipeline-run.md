# Plan: start an orchestration pipeline run from `bin/pipeline` (GH #175)

Branch: `feat/gh-175-cli-start-an-orchestration-pipeline-run-from-bin`

The issue's design holds up against the current code. No `Archspec.rb` change is needed: every new file falls under an existing layer glob, and `archspec_todo.yml` stays empty.

- application: `lib/orchestration/cli/*`, `app/services/orchestration/*`, the form
- interface: controller, components
- domain: `Pipeline` model

## Decisions

- **Exit codes:** exactly as in the issue. dry-cli's own parse errors exit 1 and that overlap with "inline failed" is accepted (no extra code).
- **Arrays without `items.enum`:** a CLI string is split on commas (`tags=a,b` becomes `["a","b"]`). An Array from the UI is used as-is.
- **Unknown keys:** refused, from the UI and the CLI (coercion error on `errors[:base]`).
- **Missing required fields:** reported by `InitialInputCoercer#missing_required`, not `#coerce`. `SchemaValidator` stays the second check in the form, which keeps the `"missing required key"` flash asserted at `spec/requests/orchestration/pipelines_spec.rb:343`.
- **Value formats:**
  - Boolean: `true`/`false`/`1`/`0`. The UI checkbox posts `"1"`.
  - Integer: `Integer(s, 10)`.
  - Number: an Integer if the string parses as one, else a Float.
  - Date: strict `YYYY-MM-DD` and a real date.
  - Non-String/Array values (e.g. a nested hash from a crafted POST) are a coercion error.
- **`Field#kind`** returns the symbols the UI uses today (`:hardcoded :checkboxes :date :select :boolean :number :text`). `JsonFieldsComponent#hardcoded_display` takes its value from the coercer too.
- **`Pipeline#asks_initial_input?(step = nil)`:** true when the schema is present and either no step is given or the step is the first enabled one. `StepComponent` keeps its precomputed `@first_enabled` (calling it per step row is an N+1 that Prosopite fails) and only swaps `initial_input_schema.present?` for `@pipeline.asks_initial_input?`.
- **`ID|NAME` resolution:** an all-digit value is looked up as an id first, then as a name; anything else is a name only. Steps resolve the same way, scoped to `pipeline.steps`. Several matches return `Ambiguous(ids)`.
- **Missing `--pipeline`:** exit 2, checked by `RunCommand` (dry-cli 1.4.1 ignores `required: true` on options).
- **Refusals:** any `Refused` from `StartPipelineRun` exits 4.
- **Step-state checks run before prompting** (`pipeline.startable_step?` in `RunCommand`), so a TTY user never answers prompts and then gets exit 4.
- **Inline run:** `StartPipelineRun` calls `PipelineRunner.new(run).run`, then reloads the run. `PipelineRunner::Busy` and `::Superseded` become `error` (exit 4). `completed` exits 0; `failed` prints `run.error` and exits 1.
- **Ctrl-C:** `RunCommand` rescues `InputPrompter::Aborted` and `Interrupt` only around the prompt phase (130, no run created). Ctrl-C during an inline run propagates, and the run is left `running` (accepted in the issue).
- **Blank answer at a prompt:** accepted only for a required array without `minItems` (stored as `[]`). Otherwise the prompter re-asks.
- **IO in RBS:** small interfaces (`_Input` with `gets`, `_Output` with `puts`/`print`) so specs can pass `StringIO` without doubles.

## Steps

### 1. Shared coercion and `Pipeline#asks_initial_input?`
- Files:
  - `lib/orchestration/initial_input_coercer.rb`, pure, with `Field` and `Result` as `Data.define`
  - `app/models/orchestration/pipeline.rb`
  - `sig/lib/orchestration/initial_input_coercer.rbs`
  - `sig/app/models/orchestration/pipeline.rbs`
- Red first:
  - `spec/lib/orchestration/initial_input_coercer_spec.rb`: each kind, unknown key, hardcoded key, `minItems`, invalid date, invalid enum, `""` as absent, absent boolean becomes `false`, comma split for plain arrays, `hardcoded_values` (moved from the form; same cases as `pipeline_run_form_spec.rb:121-184`).
  - `spec/models/orchestration/pipeline_spec.rb`: `asks_initial_input?` with no schema, no step, first enabled step, later step, disabled first step.
- Done when: both specs are green, Steep passes on `lib/`, `rbs_audit` covers the new file.

### 2. The UI goes through the coercer (the bug fix)
- Files:
  - `app/forms/orchestration/pipeline_run_form.rb`: takes `initial_input: Hash[String, untyped]?`; coercion errors go to `errors[:base]`; `hardcoded_values`/`hardcoded_value_for` removed; `first_enabled_step?` replaced by `asks_initial_input?`
  - `app/components/ui/json_fields_component.rb`
  - `app/components/orchestration/step_component.rb`
  - controller: only the argument rename to `initial_input: params[:initial_input]&.to_unsafe_h`
  - sigs for the form and `JsonFieldsComponent`
- Red first:
  - `spec/requests/orchestration/pipelines_spec.rb`: `"5"`/`"1"` for integer/boolean fields store `5`/`true` (**must be red before the form change**); a blank date is dropped; an unchecked required boolean is stored as `false`; an unknown key is refused.
  - `spec/forms/orchestration/pipeline_run_form_spec.rb`: switch `ActionController::Parameters.new` (lines 109, 176, 189, 322, 329) to plain Hashes; coercion errors land on base.
  - `spec/components/ui/json_fields_component_spec.rb`: kinds unchanged.
- Done when: all `POST .../run` request specs are green, including the existing "no schema ignores params" case.

### 3. Services, and the controller delegates
- Files:
  - `app/services/orchestration/resolve_pipeline.rb`
  - `app/services/orchestration/start_pipeline_run.rb`
  - `app/controllers/orchestration/pipelines_controller.rb#run`
  - sigs under `sig/app/services/orchestration/`
  - Both services: `def self.call` and `def call`, `Result = Data.define(..., :error) { include ServiceResult }`, error classes nested in the service (`NotFound`, `Ambiguous(ids)`, `Refused(messages)`), no `raise` (`App/Service*`, `App/NoRaiseInService`).
- Red first:
  - `spec/services/orchestration/resolve_pipeline_spec.rb`: by id, by name, digit name, missing, ambiguous, step by id/name, step missing.
  - `spec/services/orchestration/start_pipeline_run_spec.rb`: enqueued (`have_enqueued_job(PipelineRunJob)`), inline completes, inline fails, refused, busy (a live claimed run).
- Done when: request specs are still green, the controller no longer names `PipelineRunJob`, and its `target_step` stays `steps.find` (still 404s).

### 4. CLI flow in `lib/orchestration/cli`
- Files:
  - `lib/orchestration/cli/input_prompter.rb`
  - `lib/orchestration/cli/run_command.rb`: no AR calls and no `ActiveRecord` constant, only model methods
  - sigs under `sig/lib/orchestration/cli/`
  - Don't add a `CLI` inflection; Zeitwerk maps `cli` to `Cli`.
- Red first:
  - `spec/lib/orchestration/cli/input_prompter_spec.rb`: pick by number or value, re-ask on invalid answer or date, blank answer rule, EOF raises `Aborted`.
  - `spec/lib/orchestration/cli/run_command_spec.rb`:
    - exit codes 0/1/2/3/4/130
    - disabled-pipeline, active-run and step-state checks happen before prompting
    - inputs on a pipeline (or step) that takes none exit 2
    - only missing required fields are prompted; booleans and hardcoded fields never are
    - non-interactive mode lists each missing field with its accepted values
    - results go to stdout; prompts and `ERROR:` go to stderr
- Done when: both specs are green with `StringIO` and no doubles, Steep passes.

### 5. `bin/pipeline run` and docs
- Files:
  - `bin/pipeline`: `PipelineCLI::Commands::Run` with `option :pipeline`, `option :step`, `option :inline, type: :boolean`, `argument :inputs, type: :array`. The body is only `exit Orchestration::Cli::RunCommand.new(input: $stdin, output: out, error: err, interactive: $stdin.tty?).call(...)`. Register as `"run"`.
  - `docs/orchestration.md`: a "Running from the CLI" section after "Running one step" (usage, value formats, exit-code table).
- Red first:
  - `spec/bin/pipeline_cli/commands/run_spec.rb` (in-process, like `upload_gist_spec.rb`): `providers=gmail,yahoo` arrives as one value and is stored as `["gmail","yahoo"]`. This replaces the issue's subprocess case, because a child process can't see transactional spec data.
  - `spec/bin/pipeline_spec.rb` (subprocess): an unknown pipeline exits 3.
- Done when: both specs are green and `bin/pipeline run --help` lists the options.

## Checks
- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop` and `bundle exec archspec check --check-todo`
- `bundle exec rbs -r optparse validate`, `bundle exec steep check`, `bundle exec bin/rbs_audit coverage --threshold=90`
- `bundle exec rigor check`
- `bundle exec brakeman --no-pager` (the controller now calls `to_unsafe_h` itself) and `bundle exec bundle-audit check --update`
- `for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done`
- `bundle exec archspec reflect` (the `Pipeline` model changes); expect no diff in `archspec_facts/`.
- No JS changes, so `pnpm` doesn't apply.

## Risks
1. dry-cli 1.4.1 ignores `required: true` on options, so `RunCommand` enforces `--pipeline`.
2. UI behaviour changes: unknown keys and invalid enum values are refused, `minItems` is enforced, blank strings are dropped.
3. `app/services/orchestration/` doesn't exist yet. The two services start that namespace. It is not part of the `orchestration` component in `Archspec.rb`, which is fine.
4. Steep doesn't check forms, components or the controller. Their RBS changes are covered only by `rbs validate` and `rbs_audit`.

## Architect amendments (supersede the sections above where they conflict)

1. Add `Pipeline#first_enabled_step?(step)`; `asks_initial_input?(step = nil)` = `initial_input_schema.present? && (step.nil? || first_enabled_step?(step))`. The form's `source_run` keeps the position check. Spec: on a pipeline without a schema, running the first step has no source run.
2. No `ResolvePipeline` service. Add `PipelineRepository.matching(ref)` and `.matching_steps(pipeline, ref)` (id-then-name rule). `RunCommand` maps empty or several results to exit 3 and lists the ids. Specs go in `spec/repositories/orchestration/pipeline_repository_spec.rb`.
3. `StartPipelineRun.call(pipeline:, input:, target_step: nil, enqueue: true)` only saves the form and optionally enqueues. With `--inline`, `RunCommand` calls `PipelineRunner.new(run).run`, rescues `Busy`/`Superseded` (exit 4) and reloads the run via `PipelineRunRepository`. Inline completes/fails specs live in `run_command_spec`.
4. The bin spec drives `Dry::CLI.new(PipelineCLI::Commands).call(arguments: [...], out: StringIO.new, err: StringIO.new)` and expects `SystemExit` with the status.
5. `Field#cast(String | Array[String]) -> [value, error?]` is used by `#coerce` and by `InputPrompter` for per-answer validation.
6. `Archspec.rb`: add `app/services/orchestration/**/*.rb` to the `orchestration` component.
7. Form RBS: alias type for the raw input instead of `untyped`.
8. Controller: pass `{}` when `params[:initial_input]` is not `ActionController::Parameters`.

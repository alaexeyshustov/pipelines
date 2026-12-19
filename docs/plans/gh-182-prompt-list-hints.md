# Plan: hints, origin and score on the prompt versions list (GH #182)

**Status:** implemented | **Base:** `origin/main` 3c554b0b

## Status of the issue's scope on `origin/main`

| Issue item | Where it stands |
|---|---|
| 1. One meaning of "active" | **Done by #301**: `active`/`activated_at` columns, partial unique index, `Prompt#activate!` (transaction clearing siblings), `#activatable?`, `ActivePromptResolver` → `Prompt.active_for_agent`. `AgentSummaryQuery` and `ExperimentsController#prompt_versions` read the column. With no active version the resolver falls back to the **agent default (nil)**, replacing the issue's "fall back to latest" (ADR 0015). No work left. |
| 2. Record origin | Step 1 |
| 3. Badge and Created column | Already in `app/views/evaluation/prompts/index.html.erb`; they move into the component in Step 4. |
| 3. Origin and score columns, no N+1 | Steps 2–4 |
| 4. Hints and empty state | Step 4 |
| 5. Request or component spec | Step 4 |
| 5. `docs/evals.md` | Step 5: origin, auto-eval wording, experiment grade definition. |
| Out of scope: Activate on the list | Already shipped by #301 (`PromptsController#activate/#deactivate`); hint copy changes to match. |

## Decisions

### Origin
- **Stored in `metadata` JSON, without `serialize`.** No migration. Not `serialize :metadata, coder: JSON`: #301 specs store `"not json"` and `'{"active":true}'` (`spec/requests/evaluation/experiments_spec.rb:597`, `spec/services/evaluation/agent_summary_query_spec.rb:146`), and with `serialize` `activate!` (`update!`) would raise on such rows. Consistent with ADR 0015: origin is written once, never filtered or `json_extract`ed; if it ever needs filtering, promote it to a column.
- **`Prompt` owns the JSON keys** via a nested value object `Prompt::Origin = Data.define(:kind, :source_prompt_id, :source_experiment_id)` with a tolerant parser (nil for nil, invalid JSON, non-Hash, unknown `kind`) and a JSON writer. `Prompt#origin -> Origin?` parses once per call; no memoized `parsed_metadata`. `Prompt::Origin::KINDS = %w[snapshot fork improver]`.
- **`PromptCreator` takes a required `origin:` (`Prompt::Origin`)** and writes `origin.to_metadata_json`. Callers: `PromptImprover` (`kind: "improver", source_experiment_id:`), `ExperimentsController#snapshot_agent_prompt` (`kind: "snapshot"`), `ExperimentWizard#fork_prompt_record` (`kind: "fork", source_prompt_id:`). Steep checks `PromptImprover`; controllers are skipped by Steep, so request specs cover them.

### Score
- **Score = weighted "Overall" of the latest completed experiment** (user decision), the number the linked experiment page shows. "Latest" = highest experiment id (as `PromptAutoEvalJob`). Shown with `ScoreFormatter.percent(..., digits: 1)`.
- **Metric set = all of the agent's metrics, inactive included**, keyed by `[agent_name, metric_name]` with `agent_name = prompt.name`. The page loads `Metric.for_agent(...)` with no `active` filter (`app/controllers/concerns/evaluation/experiment_stats.rb:13`). Results whose metric was deleted are ignored.
- **One weighting rule: `Evaluation::WeightedGrade`** in `lib/evaluation/weighted_grade.rb` (application layer, next to `SampleGrade`; experiment-level counterpart of ADR 0012's sample rule).
  - `self.call(scores: Hash[String, Float?], metrics: Array[Metric]) -> Float?`
  - Skips nil scores, scores without a matching metric and metrics with weight ≤ 0; nil when total weight is 0.
  - Not a model method (domain can't call application code; per-record would N+1). Not inside the query (the page would need an extra input and query).
  - Callers in this change:
    - `ExperimentDetailComponent#overall_avg` → `WeightedGrade.call(scores: per_metric_avg, metrics:)`; delete `metric_weights`.
    - `Evaluation::Improvement::ListExperimentsTool` joins (arithmetic only): keeps its `active_for_agent` metric set and exact output `WeightedGrade.call(...)&.round(2) || 0.0`; delete `weighted_average`, `accumulate_weights`.
    - `Evaluation::SampleGrade` keeps name, API and spec, and delegates to `WeightedGrade`.
- **Fixes a latent crash.** `EvaluationResult.per_metric_averages` returns nil for a metric whose scores are all nil (SQL `AVG` of NULLs; `Grade#score` may be nil), and today's `overall_avg` does `avg * weight` → `NoMethodError`, breaking the experiment page. `WeightedGrade` skips nil; reproduce red first.
- **One per-metric SQL: `EvaluationResult.per_metric_averages_by_experiment(experiment_ids) -> Hash[Integer, Hash[String, Float?]]`** (domain layer). Metric names come from `Justification.metric_name` via `justification_join_source`. `per_metric_averages(experiment)` delegates to it; `PromptScoreQuery` and `ListExperimentsTool` use it (the tool drops `accumulate_metric` and its own join). Domain layer because `Experiment#per_metric_averages` must share it.
- **`Evaluation::PromptScoreQuery`** in `app/services/evaluation/`, shaped like `PassRateQuery`: `self.call(prompt_ids:)`, `Result(by_prompt:)`, `Score = Data.define(:experiment_id, :score)`. Queries, constant for any N:
  1. latest completed experiment per prompt: `Experiment.where(prompt_id:, status: "completed").group(:prompt_id).maximum(:id)`
  2. `EvaluationResult.per_metric_averages_by_experiment(ids)`
  3. agent names: `Prompt.where(id:).pluck(:id, :name)` (or join into query 1)
  4. `Metric.for_agent(names)`
  Returns `{}` with no further queries when `prompt_ids` is empty or nothing is completed.

### List
- **`Evaluation::PromptListComponent.new(prompts:, scores:)` wrapping `UI::LegacyTableComponent`**, like `MetricListComponent`. Hints, empty state and Compare button live inside it. Not `UI::DataTableComponent` (no action column or `prompt-compare` hooks).
- **No per-row queries in the component**: never call `Prompt#activatable?` (runs `experiments.exists?`) or associations. `App/NoQueriesInComponent` doesn't catch model methods; Prosopite in the request spec does.
- **"Fork of vN" resolved in memory** via `prompts.index_by(&:id)`; missing source shows "Fork". "Improved from experiment #N" links to the experiment (a deleted experiment 404s; acceptable).
- **Activate stays on every row** (user decision); non-activatable rows show the existing alert.
- **Controller passes loaded data:** `@prompts = Prompt.order(:name, version: :desc).to_a`, `@scores = PromptScoreQuery.call(prompt_ids: @prompts.map(&:id)).by_prompt`.
- **Hints are always-visible help text above the table.** Empty state replaces table, hints and Compare button. Draft copy:
  - *Active* is the version pipelines run with. A version can be activated once it has a completed experiment or was active before; Deactivate falls back to the agent's default prompt.
  - *Score* is the weighted overall grade of the version's latest completed experiment.
  - *Diff* compares this version's prompt text with the agent's newest other version, so older versions are diffed against the newest one (user decision: describe, don't change).
  - *Compare Experiments* compares two selected versions' per-metric averages and unweighted overall average (so it can differ from Score); both need a completed experiment. (`Comparison` uses `EvaluationResult.overall_average`; see follow-ups.)
  - *Improve Prompt* is on the agent's latest experiment page and creates a new version; it is evaluated automatically if the agent already has a completed experiment.
  - *Empty state:* "No prompt versions yet. Create the first one in the experiment wizard: pick an agent on the Agent & Prompt step and use '+ Create new version from current agent settings'." Links to `new_evaluation_experiment_path(step: 1)`.

## Steps

### 1. Record origin when a version is created
- Files: `app/models/evaluation/prompt.rb` (`Origin`, `#origin`); `app/services/evaluation/prompt_creator.rb`; `lib/evaluation/prompt_improver.rb`; `app/controllers/evaluation/experiments_controller.rb`; `app/controllers/concerns/evaluation/experiment_wizard.rb`; sigs `sig/app/models/evaluation/prompt.rbs`, `sig/app/services/evaluation/prompt_creator.rbs`.
- Red first: `spec/models/evaluation/prompt_spec.rb` (`#origin` nil for nil, `"{}"`, `"not json"`, JSON array, unknown kind; round-trips each kind); `spec/services/evaluation/prompt_creator_spec.rb`; `spec/requests/evaluation/experiments_spec.rb` (snapshot; fork + source id); `spec/lib/evaluation/prompt_improver_spec.rb` (improver + experiment id). Existing non-JSON metadata specs stay green.
- Then `bundle exec archspec reflect --environment test`.

### 2. Shared weighting rule and per-metric SQL
- Files: `lib/evaluation/weighted_grade.rb` + sig; `app/models/evaluation/evaluation_result.rb` (`per_metric_averages_by_experiment`, `per_metric_averages` delegates) + sig; `app/components/evaluation/experiment_detail_component.rb`; `lib/evaluation/improvement/list_experiments_tool.rb`; `lib/evaluation/sample_grade.rb`.
- Red first:
  - `spec/lib/evaluation/weighted_grade_spec.rb` (weights; nil score skipped; unmatched score skipped; weight ≤ 0 skipped; zero total → nil), with `build(:evaluation_metric)`, no doubles.
  - `ExperimentDetailComponent` spec reproducing the crash: a metric whose results all have nil score renders without error.
  - `EvaluationResult.per_metric_averages_by_experiment` model spec (several experiments, nil average).
  - Existing `SampleGrade`, `ListExperimentsTool`, `ExperimentDetailComponent` specs stay green (tool output unchanged).
- Then `bundle exec archspec reflect --environment test` (model changed).

### 3. Score query
- Files: `app/services/evaluation/prompt_score_query.rb` + sig.
- Red first, `spec/services/evaluation/prompt_score_query_spec.rb`: latest completed experiment id and weighted score per prompt; ignores pending/running/failed; prompts without a completed experiment absent; completed experiment with no results → `score: nil`; inactive metric with results counts; result of a deleted metric ignored; score equals `ExperimentDetailComponent`'s Overall for the same data; empty `prompt_ids` → `{}`; **query count is equal for 1 and 3 prompts** (`sql.active_record` pattern, as `spec/lib/evaluation/active_prompt_resolver_spec.rb`).

### 4. List component, controller and view
- Files: `app/components/evaluation/prompt_list_component.{rb,html.erb}` (columns: checkbox, Agent, Version, Active badge, Origin, Score, Created; actions Diff and Activate/Deactivate unchanged); `PromptsController#index`; `app/views/evaluation/prompts/index.html.erb` (header + component; `herb:disable` moves with `<a href="#">`); sigs for component and controller; `spec/components/previews/evaluation/prompt_list_component_preview.rb` (`default`, `empty`).
- Red first: `spec/components/evaluation/prompt_list_component_spec.rb` (badge only on active row; origin labels "Snapshot", "Fork of v1", "Improved from experiment #N" linked, "—" legacy; score linked to `evaluation_experiment_path` or "—"; each hint; empty state link, no Compare button); `spec/requests/evaluation/prompts_spec.rb` (≥3 prompts across 2 agents with completed experiments, results and mixed origins → 200, no Prosopite error; empty state; activation specs stay green). Origin traits in `spec/factories/evaluation.rb`.

### 5. Docs and verification
- `docs/evals.md`:
  - "Prompt Versioning": `metadata.origin` (kinds, source ids, legacy rows have none) and the Prompts page columns.
  - Line 43: experiment grade is the weighted mean of per-metric averages over all of the agent's metrics (`Evaluation::WeightedGrade`), not "the mean over samples".
  - Auto-eval wording there and in "Automated Evaluations": `PromptAutoEvalJob` skips when the agent has no completed experiment.
- Check the final diff for any `PromptCreator.call` without `origin:`.

## Checks
- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop`, `bundle exec archspec check --check-todo`, `bundle exec archspec reflect --environment test` (after Steps 1 and 2; commit regenerated facts)
- `bundle exec rbs -r optparse validate`, `bundle exec steep check`, `bundle exec bin/rbs_audit coverage --threshold=90`
- `bundle exec rigor check`
- `bundle exec brakeman --no-pager`
- ERB changed: `pnpm herb:lint`, `bundle exec herb analyze .`

## Deviations
- `WeightedGrade` takes `Hash[String, Float?]` (Steep rejects `Numeric#to_f`).
- `Prompt::Origin` has a custom `initialize` with keyword defaults.
- Herb disable comment sits at the top of the component template.
- Sigs widened to `Float?` in `comparison.rbs` and `experiment.rbs`; `Metric.for_agent` accepts an array.
- `WeightedGrade` ignores negative weights (previously counted; forms enforce min 0).

## Out of scope / follow-ups
- #416: route `Comparison` and the dashboard's `AgentSummaryQuery#fetch_evaluation_stats` through `WeightedGrade` (both unweighted today).
- Moving off `UI::LegacyTableComponent`; changing Diff's comparison target; disabling Activate on non-activatable rows.

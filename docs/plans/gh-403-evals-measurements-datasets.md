# Plan: evaluation measurements, tracked and DB-only datasets (GH #403)

**Status:** PR 1 to 5 merged (#408, #420, #454, #457, #460); PR 6 implemented (PR number pending) | **Issue:** #403 | **Decisions:** user, 2026-12-17

This file keeps the handoff decisions and the PR split. PR 6 is one PR with six ordered, independently green steps.

## Decisions (user, 2026-12-17)

1. Cost and time are plain numbers, not scores: no metric kind, no weight in `SampleGrade`, no pass/fail in the app or the gates, no `limit :cost, max:`.
2. Cost counts the agent only. Judge calls are excluded.
3. Synthetic datasets are tracked as files in git. Production-seeded datasets stay DB-only. Both kinds run in experiments identically.
4. A line removed from a dataset file retires its sample (`retired_at`) instead of deleting it.
5. Validity uses an inferred input schema, committed as the agent's `input_schema`. An LLM drafts it from the prompt when there are no production runs.
6. Gate cassettes are content-addressed (PR 2): one cassette per case, named from the case's `content_key` plus the model, matched on `method`, `uri` and `body`, recorded `:once`. A rake task sweeps orphans.
7. The first quality report covers validity, exact duplicates and discriminative power.

## PR split

| PR | Scope | State |
|---|---|---|
| 1 | Per-sample measurements: `duration_ms`, `input_tokens`, `output_tokens`, `cost` on `Evaluation::Sample`; latency and cost in the experiment views; per-case gate report line | merged, #408 |
| 2 | Content-addressed gate cassettes and the orphan sweep (design §3) | merged, #420 |
| 3 | Dataset files: `DatasetFile`, importer, exporter, rake tasks, migrations, PII guard, remove Resync | merged, #454 |
| 4 | Schema inference and generation-time validity | merged, #457 |
| 5 | Quality report v1 (validity, exact duplicates, discriminative power) | merged, #460 |
| 6 | Gate file datasets, CI, stored quality report, dataset pages, embedding/LLM checks, agreement | in review (below) |

## PR 1 (done)

- Stored by `Evaluation::Sampler`: the agent's duration, non-cached tokens and cost, taken from the trial. Cost sums the trial's succeeded provider attempts, including LLM calls made by the agent's tools; it is nil when there are none or one has no registry price.
- `Evaluation::ExperimentMeasurementsQuery`: nearest-rank p50 and p95 latency, total and mean cost, `cost_partial`.
- `ExperimentUsageQuery::Usage` gets `judge_cost`; the app shows agent cost and total LLM cost separately.
- Gate: `AgentEvaluation` times each `agent.ask`; the spec has one example per case and prints a report line.

## PR 2 (#420)

**Verified facts.** The gate had no committed cassette: it used one `evals/emails_classifier` cassette with `[:method, :uri]` and `:new_episodes`, and the handoff's claim that the gate already matched on body was wrong. `evals/support/vcr.rb` (step cases, `persist_with: :evals`, body match, `:once`) is a different mechanism for the document cases.

**Design as built.**
- `Evaluation::ContentKey.call(input:, expected_tool_calls:)` (`lib/evaluation/content_key.rb`): SHA-256 of the canonical JSON (keys stringified and deep-sorted, array order kept, nil expected calls equal `[]`). PR 3's `DatasetFile` reuses it, so a gate case and its future file line get the same key.
- `AgentEvaluation.cassette_name(test_case)` = `evals/<agent>/<content_key>-<model>`; the model has characters outside `[A-Za-z0-9._-]` replaced by `_`; the judge model is not in the name. Cassettes live in `spec/cassettes/evals/`.
- `AgentEvaluation::CASSETTE_OPTIONS` = `record: :once`, `match_requests_on: %i[method uri body]`, `record_on_error: false`. `discard_failed_cassette!` keeps a failed first recording from being written.
- `rake evaluation:sweep_gate_cassettes[remove]` (`Evaluation::Tasks.sweep_gate_cassettes`, `Evaluation::CassetteSweep`): lists cassettes whose `<agent>/<content key>` no case references; deletes only with `remove`; refuses to remove when nothing is referenced. The model suffix is ignored, so a model change does not orphan every cassette (a stale cassette from an old model is not flagged).
- A changed prompt or judge model keeps the cassette name and fails loudly on the body mismatch; the fix is to delete `spec/cassettes/evals/<agent>/` and re-record.

**Decisions on the open questions (user).** Commit the recorded cassettes; the sweep loads cases from `spec/evals/**/*_evaluation.rb`; the sweep covers the gate only (not `evals/cassettes/documents/`); the judge model stays out of the name.

**Recording.** `source .env && EVALS=1 op run --env-file <(op environment secret list "$OP_ENV" --reveal --format=dotenv) -- bundle exec rspec spec/evals` (needs `MISTRAL_API_KEY` and `OPENAI_API_KEY`). Never with `COVERAGE=true`.

## PR 3 (dataset files)

**Answers (user, 2026-12-22).**
1. A synthetic dataset built from production few-shots is exportable, behind the PII guard.
2. The exporter rejects local DB ids in inputs; it never rewrites.
3. An experiment records the samples it ran on (`evaluation_experiments.dataset_sample_ids`, json, set at start).
4. Resync is removed entirely (route, controller action, wizard button and dialog, `resync` JS controller, specs, sigs). Synthetic datasets come from files and generated code; production-based datasets come from existing runs via `rake evaluation:seed_dataset`. The rake task and `DatasetSeeder` stay.

**Design.** Files at `evals/datasets/<agent_slug>/<name_slug>.jsonl`: a header line, then `{expected_tool_calls, input, key}` lines sorted by `key`, deep-sorted compact JSON. `key` is `ContentKey` (optional on read, always written). New code in `lib/evaluation/`: `DatasetFile` (pure), `DatasetFileImporter`, `DatasetFileExporter`, `DatasetExportGuard`, rake `evaluation:import_datasets[path]` and `evaluation:export_dataset[id]`. Migrations: `source`, `source_path` (unique where not null), `metadata` on datasets; `content_key` (unique with `dataset_id`, retired rows included) and `retired_at` on dataset samples; `dataset_sample_ids` on experiments. `DatasetSample.active` is used to pick samples. `DatasetSeeder` and `SyntheticDatasetJob` few-shots use `source: db` only. The importer never destroys. No real dataset file is committed; moving the gate cases is PR 6.

**Architect changes (required before the tester).**
1. Pin every experiment to its recorded samples, not `active`: `Experiment#run_dataset_samples` is used by `ExperimentJob` start and recovery, `run_finished_above_threshold?` and `ExperimentDetailComponent`. The migration backfills old experiments from their current sample ids, so there is no nil branch.
2. The exporter refuses datasets with any `source_run_id` sample (seeded `expected_tool_calls` carry real tool results).
3. Guard rules. Pure `call(inputs:, production_inputs:)`; production inputs come from a new `Orchestration::AgentRunsQuery` method. A string leaf of 20+ chars (squish, downcase) that is a substring of any production input string of the agent, any run status, is a violation. Keys `id`, `*_id`, `*_ids` at any depth with Integer, all-digit string, or array of those are violations. Messages never echo production text.
4. Path safety. `source_path` = `<agent.demodulize.underscore>/<name.parameterize(separator: "_")>.jsonl`, validated on the model (`\A[a-z0-9_]+/[a-z0-9_-]+\.jsonl\z`). The exporter resolves under the real root and refuses an existing file or a taken path. The importer rejects files outside the root and checks the header agent against the directory slug.
5. Exporter ordering. `root:` injectable. In the transaction: update the DB, write a temp file in the target directory, `File.rename` as the last statement; on any raise delete the temp file. A file left by a failed commit is accepted.
6. Importer. A matching retired key is unretired; an edited line retires the old row and creates a new one; an empty or missing file is refused.
7. `with_record_counts` puts `retired_at IS NULL` in the JOIN condition. The count shown for a dataset counts active samples.
8. `SyntheticDatasetJob` few-shot pick: `source: db`, active samples, `source_run_id` filter kept, and `metadata` (`generator`, `few_shot_run_ids`) recorded.
9. `DatasetCases.call` (no non-spec callers) returns active samples.
10. Docs: `docs/evals.md`, `docs/schemas.md`, ADR `docs/adr/0022-tracked-dataset-files.md`. Regenerate `archspec_facts/`.

**Steps.** 1 migrations and scopes; 2 `DatasetFile`; 3 importer, `import_datasets`, seeder scoping; 4 guard, exporter, `export_dataset`, synthetic job provenance; 5 experiments use recorded samples; 6 remove Resync; 7 docs and ADR.

## PR 4 (schema inference, generation-time validity)

**Decisions (user, 2026-12-29).** Committed schemas are hand-written from the prompts, loose (no `enum`, `required` only for documented keys; fake data, the DB is empty). `RecordsNormalizer.records_to_normalize` has no declared item type (the prompt shows a placeholder list), so `items` stays open. Committed `input_schema` is also enforced on production runs by `ActionExecutor`. A generation where every input is rejected ends as an `error` draft.

**Design.**
1. `Orchestration::SchemaValidator` gains union `type` arrays, `"null"` and `enum` at any node (it skips non-String types today, so inferred schemas would check nothing). Check the `email_ingestion.json` `gmail`/`yahoo` enum against the CLI and `InitialInputCoercer`.
2. `Evaluation::SchemaInference.call(inputs, max_enum: 5, min_repeats: 2)`, pure. Type is the union of seen types (integer + float = `number`, nil = `null`, single type stays a string); `required` when every object at the path has the key; strings become `enum` when at most `max_enum` (5) distinct and each distinct value is seen at least `min_repeats` (2) times; recurse objects and arrays (items merged; an always-empty array has no `items`); no `additionalProperties: false`; deep-sorted output. Empty input raises `ArgumentError`. Every input passes the schema it produced.
3. `Evaluation::SchemaDraftAgent` (`AuxiliaryAgent`, temperature 0, free text) and `Evaluation::SchemaDrafter`: sends `Prompt.effective_system_prompt_for`, parses JSON, requires an object root, else `ArgumentError`. Persists nothing.
4. Rake `evaluation:draft_input_schema[AgentName]` (`Evaluation::Tasks.draft_input_schema`): infers from active `source: db` samples with `source_run_id` of the agent's dataset, else the LLM draft. JSON on stdout, source line on stderr, no DB writes. Unknown agent or missing argument raises `ArgumentError`.
5. `SyntheticDatasetJob`: reads `Orchestration::Agent.named(agent_name)&.input_schema`; drops invalid inputs; `metadata` gets `rejected_count` and `input_schema` (`validated` or `none`); the schema goes into the generator prompt; all rejected = `error` draft, no dataset; duplicates are counted after validation.
6. `db/seeds.rb` `AGENT_DEFINITIONS` gets `input_schema` for EmailsClassifier and RecordsNormalizer (`config.key?(:input_schema)`, like `output_schema`). A spec checks the gate golden inputs pass the EmailsClassifier schema. `docs/evals.md` documents inference, the rake task, the review step and the new `metadata` keys; drafts using keywords the validator ignores (`oneOf`, `format`) pass unchecked.

**Steps.** 1 validator; 2 inference; 3 drafter; 4 rake task; 5 job; 6 seeds and docs. Each is red specs first, then green.

## PR 5 (quality report v1)

**Decisions (user, 2026-12-29).** Rake task only, computed on demand, nothing persisted (job, stored report and dataset page go to PR 6). Nil `passed` = ungraded. Variant = `(samples.prompt_id, experiment.sample_model)`. Cross-dataset = same agent, active rows. The task never fails on findings.

**Facts.** No dataset page exists. There is no `SampleGrade`: `EvaluationResult` is one row per sample and metric, `passed` nil without a minimum. Seeded samples have no `content_key`, so only they can hold exact duplicates. A nil `sample_model` means the agent's default at run time.

**Design.** `Evaluation::DatasetQuality.call(dataset:)` (`lib/evaluation/`) over ACTIVE samples returns `Report = Data.define(:dataset_id, :sample_count, :validity, :duplicates, :discrimination)` (plain `#to_h`). Pure checks in `lib/evaluation/dataset_quality/`; `Evaluation::SampleDiscriminationQuery` (`app/services/evaluation/`, returns `Result = Data.define(:rows)`).
1. **Validity.** `SchemaValidator#validate!` against `Agent.named(agent_name)&.input_schema`. `{status: checked|no_schema|no_agent, valid:, total:, invalid: [{sample_id:, error:}]}`; `no_agent` when `agent_name` is nil or no such agent; errors carry the path only.
2. **Duplicates.** Keys recomputed with `ContentKey`; a sample with `source_run_id` uses the input-only key `ContentKey.call(input:, expected_tool_calls: nil)`, others the full key. `{exact: [{sample_ids:}], conflicting: [{sample_ids:}], cross_dataset: [{sample_id:, other: [{dataset_id:, sample_id:}]}] | nil}`. `conflicting` = same input-only key, 2+ distinct full keys, samples without `source_run_id` only. `cross_dataset` matches on the input-only key for every sample, other datasets of the agent, active rows (`Dataset.for_agent`), nil when `agent_name` is nil.
3. **Discrimination.** Query: per-metric rows `[dataset_sample_id, prompt_id, sample_model, experiment_id, passed]` from results -> samples -> experiments, completed experiments of the dataset, active dataset samples, fixed statement count. Per experiment a sample is `fail` if any non-nil `passed` is false, `pass` if at least one is graded and all graded are true, otherwise absent (all nil or no rows). Per variant, only pass/fail verdicts vote by majority; a tie makes the variant inconsistent for that sample and drops it. Labels `always_pass`, `always_fail`, `mixed`, `ungraded` (fewer than 2 grading variants). `{status: ok|insufficient, experiments:, variants:, labels: {..sample_id lists}, inconsistent: [sample_ids]}`; `insufficient` (fewer than 2 distinct variants) still outputs labels, all `ungraded`.
4. **Rake.** `rake "evaluation:dataset_quality[id]"` -> `Evaluation::Tasks.dataset_quality(id, out:, err:)`: pretty JSON on stdout, one summary line on stderr (findings, experiments that contributed rows, variants). Missing id raises `ArgumentError`, unknown id `RecordNotFound`; no writes.
5. **Docs** (`docs/evals.md`): definitions; known limits (nil model is its own "default" variant; metric sets can differ between experiments; identical prompt versions count as separate variants; an edited file line is a new, ungraded sample; experiments pinned to retired samples add nothing).

**Steps.** 1 validity and duplicates; 2 discrimination and query; 3 orchestrator; 4 rake task; 5 docs. Each red specs first, with `sig/` files (`dataset_quality{,/*}.rbs`, the query, `Tasks.dataset_quality`). Query-count spec reuses the `sql.active_record` counter from `prompt_score_query_spec.rb`.

## PR 6 (gate file datasets, stored quality report, dataset pages, later checks, CI)

**Decisions (user, 2026-12-30).** One PR, one commit per step. Coverage uses an LLM per hint (not embeddings). `hints` is stored in the file header as an optional key (format stays version 1). Recompute by button only, never after an experiment. Agreement is `not_applicable` on production datasets. Gate replay is a step in the existing RSpec job, without `COVERAGE`. Numbers and findings only; nothing gates.

**Facts.** No dataset page or quality columns exist. Gate cases are inline (`golden`, symbol keys); `ContentKey` stringifies keys and the inputs are already deep-sorted, so `evals/datasets/emails_classifier/golden.jsonl` keeps cassette names and bodies. Cassettes hold agent and judge calls, so replay is keyless. CI excludes `:eval`. `SyntheticDatasetJob` metadata has no `hints`; the `DatasetFile` header has no `hints` key. `DatasetSample` is not embeddable.

**Architect changes (2026-12-30, applied).**
- `Evaluation::DatasetsController` and `resources :datasets` exist (`#generate`); extend them.
- Recompute is button only: no enqueue after generation, import or experiments.
- `hints` is an array of non-blank strings (the job splits the text area, capped at 1000 chars, on newlines); optional `hints` header key, written only when non-empty; the importer sets or deletes it as the header says; ADR 0022 amended.
- `Dataset#quality_stale?`: digest = SHA-256 of sorted active sample ids plus hints (no `ContentKey` in a model). The index computes staleness in one grouped query in the controller. Report has a `version` key.
- `DatasetQuality.call(dataset:, semantic: false)`: pure checks always; embedding and LLM checks only from the job. The rake task stays cheap.

**Design.**
1. `AgentEvaluation.golden_file(path)` (path from `Rails.root`) builds `RubyLLM::Evaluation::Case` through a `DatasetCases.case_for(id:, input:, expected_tool_calls:)` that `for_sample` delegates to (no `DatasetSample.new`); checks the header agent lazily; ids `index + 1`; `golden` removed. Data in `evals/datasets/emails_classifier/golden.jsonl`; case names change to `sample-N` in key order (cosmetic).
2. CI: gate step `env -u COVERAGE bundle exec rspec spec/evals` with `EVALS=1` in the RSpec job (no dummy keys needed); `CASSETTE_OPTIONS` becomes a method using `record: :none` under `CI`; `rake "evaluation:sweep_gate_cassettes[check]"` exits non-zero on orphans or when no case is referenced; a spec parses every `evals/datasets/**/*.jsonl` with the importer's checks (header agent = directory slug, `SOURCE_PATH_FORMAT`).
3. `evaluation_datasets.quality_report json`, `quality_computed_at`, `quality_samples_digest`; `Dataset#samples_digest`, `#quality_stale?`. Thin `Evaluation::DatasetQualityJob` (`discard_on RecordNotFound`, one `update!`).
4. Pages: `datasets#index`, `#show`, member `post :quality` (enqueue, guard against double click); components with previews and specs, no queries in components; linked from the dashboard and experiment detail; shows "N experiments since computed".
5a. Embedding checks: `DatasetSample has_many :embeddings, dependent: :destroy` plus `embedding_parts`; near-duplicates (cosine >= 0.95, sqlite-vec neighbours, exact duplicates excluded), diversity, realism (vs active `source_run_id` samples of `source_db` datasets; `no_production`, `not_applicable` on production datasets); `unavailable` on error, `too_large` above 500 samples. `archspec reflect`.
5b. Coverage: hints through the header, job metadata and the importer/exporter; one structured-output LLM call (`MetricExtractionAgent` pattern) judging all hints against truncated samples (about 2k chars each, total budget, `too_large`), samples framed as untrusted, `source_run_id` samples skipped; `no_hints`, `unavailable`.
6. Agreement (non-production datasets): per-variant pass rates from `SampleDiscriminationQuery` rows over this dataset and the agent's production datasets (`source_db` with a `source_run_id` sample), share of variant pairs ranked alike; `insufficient` with fewer than 3 shared variants; `not_applicable` on production datasets. Docs, ADR 0014 note, ADR 0027 for the stored report.

**As built (5a).** Near-duplicates and diversity compare pairs in Ruby over vectors read back from `Embedding` (no sqlite-vec), so they are capped at 500 active samples (`too_large` above); the embedder is called in slices of 32 (`Semantic::EMBED_SLICE`).

**Steps.** 1 gate file; 2 CI; 3 columns, digest, job; 4 pages; 5a embedding checks; 5b hints and coverage; 6 agreement and docs. Each red specs first, with sigs. All six done.

## Housekeeping

- The #403 issue text still says `evals/support/vcr.rb` already matches on body for the gate; it should say the gate had no committed cassettes (still to edit on GitHub).
- `gh issue view` and `gh pr edit` fail on the Projects (classic) GraphQL field. Use `--json` for views and `gh api -X PATCH` for edits.

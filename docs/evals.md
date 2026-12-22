# Evaluations

Measures AI agent quality using native `RubyLLM::Judge` and `RubyLLM::Evaluation` ([ADR 0012](adr/0012-native-rubyllm-evaluation.md)). Code lives in `app/{models,services,jobs}/evaluation/` and `lib/evaluation/`.

**Namespace rule:** Inside `module Evaluation`, always qualify `RubyLLM::Evaluation` (bare `Evaluation` resolves to the app namespace).

## Execution Flow & Jobs ([ADR 0009](adr/0009-experiment-phases-and-partial-sampling-threshold.md))
- `Evaluation::ExperimentJob` transitions `Experiment` (`pending -> running`, AASM), sets `pending_samples_count`, and enqueues one `Evaluation::SampleJob` per `DatasetSample` (re-running on `running` only re-enqueues un-sampled rows when no `SampleJob` is queued/claimed).
- `Evaluation::SampleJob` runs inside `Evaluation::UsageScope.call(experiment)` (idempotent: reuses existing `Sample`, skips already-graded): `Sampler` -> `Grader` -> `Grader::ResultWriter` (one transaction) -> atomic counter decrement under `with_lock`. At zero, completes if `samples.count >= 80%` (`COMPLETION_THRESHOLD`), else fails.
- **Retries:** No job retry on `RubyLLM::Error` (RubyLLM retries/falls back itself; deletes half-finished `Sample` and releases slot). One outer retry (`attempts: 2`) on transport errors (`RubyLLM::ConnectionError`, `Net::OpenTimeout`, `Net::ReadTimeout`).

## Datasets & Bounds
- `Dataset#name` max 255 chars; `DatasetSample` holds `input` JSON + nullable `expected_tool_calls` (no reference-answer column).
- Sample count bounds (`Evaluation::Dataset::SAMPLE_COUNT = 1..50`, `DEFAULT_SAMPLE_COUNT = 20`, parsed base-10 to prevent octal) enforced across `generate`, `resync` (`DatasetSeeder`), `rake evaluation:seed_dataset`, and clamped in `SyntheticDatasetJob#perform`. `SyntheticDatasetJob` truncates `hints` to 1,000 chars and validates `agent_name` against `Evaluation::Prompt`.

## Sampler & Measurements ([ADR 0008](adr/0008-sampler-real-tool-calls-with-write-blocking.md), [ADR 0018](adr/0018-email-tools-scoped-to-chat.md))
- `Evaluation::Sampler` runs the agent via `Orchestration::SamplingGateway.build` inside `RubyLLM::Evaluation` (`evaluator false`), blocking `readonly? == false` tools (`"[write tool blocked during sampling]"`) and scoping `Emails::GetTool` to ids listed in the same chat.
- Per-sample agent-only measurements (plain numbers, no pass/fail, excludes judge and failed attempts): `duration_ms` (whole trial: setup + `agent.ask` + teardown), non-cached `input_tokens`/`output_tokens`, `cost` (agent + tool LLM calls; nil when unpriced e.g. Ollama). `ExperimentMeasurementsQuery` computes p50/p95 via `Evaluation::Percentile` and summed cost (`"(partial)"` if any measured sample has nil cost). Comparison page shows both latencies + p50 delta across any models, and cost side-by-side.
- **Total experiment cost (`ExperimentUsageQuery`):** sums all `ruby_llm_usages` owned by the experiment via `UsageScope` (sampling + judge + prompt improvement); differs from agent-only cost by design.

## Grading & Prompts ([ADR 0015](adr/0015-explicit-prompt-activation.md))
- `Evaluation::Grader` runs one `RubyLLM::Judge#judge` call per sample across active agent `Metric`s (`kind`: `probability | score | choice`, `minimum`, `weight`). Judge model resolved by `Judge::ModelChoice` (`experiment.evaluation_model` -> `LlmModels.judge` `gpt-6-luna` -> `jev-latest`).
- `GradeNormalizer` maps all answers to `0.0..1.0` (`nil` excluded). `Evaluation::WeightedGrade` computes weighted mean across all agent metrics (including inactive, skipping nil averages, deleted metrics, weights `<= 0`; `SampleGrade` delegates). *Note (#416):* `Comparison` and `AgentSummaryQuery#fetch_evaluation_stats` still use unweighted `EvaluationResult.overall_average`.
- Justifications are derived deterministically from judge distributions for `PromptImprover` (no second LLM pass). `LoadSamplesTool` wraps samples in `<untrusted_sample>` tags (escaped, 4,000 chars, max 20).
- `Evaluation::Prompt` rows are immutable snapshots except `active` (partial unique index on `name WHERE active`) and `activated_at`. Created via `Evaluation::PromptCreator` with required `origin:` (`snapshot | fork | improver` stored in plain JSON `metadata.origin`), which enqueues `Evaluation::PromptAutoEvalJob` (runs an experiment only if the agent already has a completed experiment).
- `ActivePromptResolver` returns the active prompt or `nil` (falling back to `Orchestration::Agent#prompt`). Prompts page Diff compares against the agent's newest other version; Activate renders on all rows (avoiding per-row `activatable?` N+1) and rejects non-activatable rows on submit.
- Metrics are scoped per agent (e.g. `Orchestration::Agents::EmailsClassifier`, `RecordsNormalizer`). `EVALUATION_LLM_MODEL` configures helper chats (`MetricSuggester`, `MetricExtractor`, `SyntheticDatasetJob`, `PromptImprover`).

## Regression Gate (`spec/evals/**`) & Step Cases (`evals/`)
- **Agent gate (`spec/evals/**`):** `Evaluation::Regression::*Evaluation` (`AgentEvaluation` base) runs tool-free golden cases via `RubyLLM::Evaluation::RSpec` (`EVALS=1 bundle exec rspec spec/evals`; default `rspec` runs offline checks only). Prints `AgentEvaluation.report_line` (times `agent.ask` only; never asserts on cost/time).
  - Cassettes: `spec/cassettes/evals/<agent>/<sha256 content key>-<sanitized model>.yml` (`record: :once`, matched on method/URI/body, `record_on_error: false` + `discard_failed_cassette!`). Prompt/judge changes require deleting and re-recording `spec/cassettes/evals/<agent>/`.
  - Orphan sweep: `bundle exec rake evaluation:sweep_gate_cassettes` (pass `[remove]` to delete).
- **Document step cases (`evals/documents/<case>/`):** Local-only cases for OCR, tagging, embedding, dedup using `evaluates_step` (accepts `:measured` trials without minimums). See [evals/README.md](../evals/README.md).

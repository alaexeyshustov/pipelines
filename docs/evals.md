# Evaluations — AI Agent Quick Reference

The Evaluations subsystem measures the quality of AI agent outputs. Grading and the regression gate use RubyLLM's native evaluation primitives (`RubyLLM::Judge`, `RubyLLM::Evaluation`); experiments, datasets, prompt versions, the dashboard and the job fan-out are in-app. See [ADR 0012](adr/0012-native-rubyllm-evaluation.md).

Inside `module Evaluation` always write `RubyLLM::Evaluation` fully qualified (the bare name resolves to our namespace).

## Infrastructure

Domain logic lives in `app/models/evaluation/`, `app/services/evaluation/`, `app/jobs/evaluation/`, and `lib/evaluation/`.

### Key Models

- **Evaluation::Dataset**: A collection of input/expected-output pairs used for testing agents.
- **Evaluation::DatasetSample**: A single test case within a dataset. Holds `input` (JSON fed to the agent) and `expected_tool_calls` (nullable JSON — present when seeded from a production run, absent for synthetic inputs). There is no reference-answer column.
- **Evaluation::Prompt**: Versioned system instructions for an agent. Each version is an immutable snapshot of `system_prompt`, `user_prompt`, and `output_schema` captured at the moment the version was created; only `active` and `activated_at` change afterwards. At most one version per agent is `active`; it supplies the system prompt to agents at runtime (see Prompt Versioning).
- **Evaluation::Experiment**: A single run of the sampler and judge against a dataset. Carries `sample_model` (the agent model) and `evaluation_model` (the judge model). AASM state machine: `pending → running → completed` (or `failed`). One counter, `pending_samples_count`, tracks unfinished samples.
- **Evaluation::Sample**: The sampler's output for one dataset sample. Holds `tool_calls` (tool name, arguments, result per call) and `output` (the agent's final response). Belongs to `Experiment`, `DatasetSample`, and `Prompt`. A sample exists only while its grading is pending or done: a failed sample is deleted.
- **Evaluation::EvaluationResult**: One metric grade for one sample. `score` is **normalized 0.0..1.0** (higher is better); `raw` holds the native answer (`to_h`), `confidence` the judge's confidence (nil for probabilities), `passed` the verdict against `Metric#minimum` (nil when no minimum).
- **Evaluation::Metric**: A rubric scoped to an agent. `kind` is `probability` (yes/no, default), `score` (ordered `levels`, an array of descriptions) or `choice` (`levels` is `{option => {description, value}}`). `minimum` (0.0..1.0, nullable) is the per-metric pass threshold; `weight` weights the metric in the sample grade.
- **Evaluation::Justification**: Text reason for a result. Derived, not model-written (see Grading).

## Evaluation Process

1. **Dataset creation**: Historical action runs or curated/synthetic examples become `DatasetSample` rows.
2. **Fan-out**: `Evaluation::ExperimentJob` starts the experiment (`pending → running`), sets `pending_samples_count` to the dataset size and enqueues one `Evaluation::SampleJob` per dataset sample.
3. **Per sample** (`SampleJob`, inside `Evaluation::UsageScope`): `Evaluation::Sampler` runs the agent, then `Evaluation::Grader` judges the sample and `Grader::ResultWriter` stores the results and justifications in one transaction. Then the job decrements the counter.
4. **Completion**: the job that brings the counter to zero completes the experiment if at least 80% of dataset samples are fully graded (`Experiment::COMPLETION_THRESHOLD`); otherwise it fails it.

## Jobs

- **Evaluation::ExperimentJob**: starts the run and enqueues the `SampleJob`s. Re-run on a `running` experiment it re-enqueues only samples that have no `Sample` yet, and only when no `SampleJob` of that experiment is still queued or claimed.
- **Evaluation::SampleJob**: sample, grade, persist, release the slot. Idempotent: an existing `Sample` is reused and grading that already ran is skipped.
- **Retry policy**: RubyLLM already retries HTTP failures and falls back across models, so a `RubyLLM::Error` that reaches the job is final: the half-finished sample is deleted, the slot is released, no job retry. Only transport errors (`RubyLLM::ConnectionError`, which the job re-raises past its `RubyLLM::Error` rescue, `Net::OpenTimeout`, `Net::ReadTimeout`) get one outer retry (`attempts: 2`); when it is exhausted the slot is released the same way. A run therefore always finishes.

## Sampler

`Evaluation::Sampler` (`app/services/evaluation/sampler.rb`) runs the agent as the body of a native `RubyLLM::Evaluation` (`evaluator false`: sampling only) built from `DatasetCases.for_sample`, and persists the captured `Evidence` (messages, tool calls, results) as an `Evaluation::Sample`. Write tools (`readonly?` false) are replaced by a no-op returning `"[write tool blocked during sampling]"`. `Emails::GetTool` reads are limited to ids the agent listed in the same chat, so a dataset input that only carries ids gets a refusal ([ADR 0018](adr/0018-email-tools-scoped-to-chat.md)).

Each sample also stores what the agent alone cost, copied from the trial: `duration_ms` (the whole trial, rounded: preparation, building the agent, `agent.ask` and teardown; no judge), `input_tokens` / `output_tokens` (non-cached only; cache reads are not counted) and `cost` (the sum of the trial's succeeded usage entries: the agent's chat plus LLM calls made by its tools, such as a nested classifier call; failed attempts, such as a retried dropped connection, are skipped like in `ExperimentUsageQuery`; nil when a succeeded call had no price, e.g. Ollama, or there were no succeeded calls). These are plain numbers with no metric kind, weight or pass/fail. The judge is not included. Samples stored before this have nil measurements and are skipped. `Evaluation::ExperimentMeasurementsQuery` reports them per experiment: nearest-rank p50 / p95 latency (`Evaluation::Percentile`) and the summed agent cost, flagged "(partial)" when at least one measured sample has a nil cost. The regression gate times only `agent.ask`, so its seconds are not directly comparable with `duration_ms`. The comparison page always shows both experiments' latency and the p50 delta, even across models, and the agent cost side by side without a delta.

## Grading

- **`Evaluation::Grader`** (`lib/evaluation/grader.rb`) builds one native `RubyLLM::Judge#judge` call per sample with one question per active metric of the agent (`Evaluation::Judge::Questions`), the sample payload as input (`Judge::Input`: instructions, input, expected and actual tool calls, output, output schema; tool calls are omitted when `expected_tool_calls` is nil), and returns `Array[Grade]`. The judge model is `experiment.evaluation_model`, resolved by `Judge::ModelChoice` (must have the `judgment` capability, falling back to `LlmModels.judge` and then RubyLLM's `default_judgment_model`).
- **Normalization** (`Evaluation::GradeNormalizer`): `Probability` → its probability; `Score` → `score / (levels - 1)`; `Choice` → `sum(probability_i * value_i)` using per-option `value` (an option with `"pass" => true` and no value counts 1.0); `nil` (unknown) is excluded.
- **Sample grade** (`Evaluation::SampleGrade`): weighted mean of the metric scores by `Metric#weight`; nil when nothing is gradeable. Experiment grade (`Evaluation::WeightedGrade`, the "Overall" on the experiment page and the Score on the Prompts page) is the weighted mean of the per-metric averages over all of the agent's metrics, inactive ones included, not the mean over samples; the dashboard shows percentages next to the pass rate (`PassRateQuery`, `MetricPassRateQuery`).
- **Justifications**: `Judge#probability/#score/#choice` return distributions with no free text. The justification is built from the native answer (metric, percentage, closest level or chosen option description, confidence, distribution). There is no second reviewer pass. `Evaluation::PromptImprover` reads these.
- **Usage**: every LLM call of an experiment runs inside `Evaluation::UsageScope.call(experiment)` so `ruby_llm_usages.owner` points at it; `Evaluation::ExperimentUsageQuery` sums tokens and cost for the dashboard. That is the experiment's **total LLM cost (incl. judge)**: sampling, judging (also reported alone as **judge cost**, the usage rows with operation `judgment`) and prompt improvement. It is not the per-sample **agent cost** above, which counts the agent only; the two numbers differ by design, and the experiment page shows both.

## Regression gate

`spec/evals/**` holds native `RubyLLM::Evaluation` classes (`Evaluation::Regression::*Evaluation`, base in `spec/evals/support/agent_evaluation.rb`). Each pins one code-defined agent (`Orchestration::Agents::*`) to a few golden cases built with `Evaluation::DatasetCases.for_sample`, runs it tool-free, and grades it with declared criteria (`evaluation :name, "...", minimum:`) on a `RubyLLM::Judge` using `LlmModels.judge`. The spec files define one example per case (what `RubyLLM::Evaluation::RSpec.evaluates` does) and print a log line per case with `AgentEvaluation.report_line`: the agent's cost, non-cached tokens and time (`agent.ask`, recorded in `agent_durations` by `#perform`). The gate reports these numbers and never asserts on them; only the judged criteria pass or fail it.

- Default `bundle exec rspec`: only the offline examples run (cases load, agent builds tool-free). The live examples are tagged `:eval` and excluded in `spec/rails_helper.rb`; nothing hits the API.
- Run the gate: `EVALS=1 OPENAI_API_KEY=... MISTRAL_API_KEY=... bundle exec rspec spec/evals`. Needs real provider keys. There is one VCR cassette per case, `spec/cassettes/evals/<agent>/<content key>-<model>.yml`, recorded once (`record: :once`) and matched on method, URI and body (`AgentEvaluation::CASSETTE_OPTIONS`). The content key is the full SHA-256 of the case's input and expected tool calls (`Evaluation::ContentKey`, independent of hash key order); `<model>` is the agent's model with characters outside `[A-Za-z0-9._-]` replaced by `_`. The judge model is not in the name. Commit the cassettes; check that they hold no secrets first (VCR filters the known key env vars).
- A prompt or judge-model change keeps the same cassette name and fails loudly on a body mismatch. The fix is to delete `spec/cassettes/evals/<agent>/` and re-record. Reordering keys inside a golden entry's input keeps the name too (the content key ignores key order) but fails on a body mismatch for the same reason.
- A failed case leaves no cassette: `CASSETTE_OPTIONS` sets `record_on_error: false` and the gate spec calls `AgentEvaluation.discard_failed_cassette!` (`VCR.current_cassette&.run_failed!`) when the report did not pass, so a failed first recording is not written.
- Editing or removing a case orphans its cassette. `bundle exec rake evaluation:sweep_gate_cassettes` lists orphans (it requires `spec/evals/**/*_evaluation.rb`, covers the gate only, and needs no `RAILS_ENV=test`); `rake "evaluation:sweep_gate_cassettes[remove]"` deletes them, but refuses to when no case is referenced. Cassettes compare as `<agent>/<content key>`, so a model change does not orphan them, and a stale cassette recorded under an old model is not flagged (same key).
- Add a case: append to the agent's `golden [...]`. Add an agent: subclass `AgentEvaluation` (`agent`, `golden`, `evaluation`) and add a matching `*_evaluation_spec.rb`.

## Step cases

The model-backed document steps (OCR, tags, embedding and duplicates) have their own cases in `evals/`, apart from the agent gate above: `evals/documents/<case>/`, cassettes in `evals/cassettes` (the gate's are in `spec/cassettes/evals`). They are run locally only; see [evals/README.md](../evals/README.md) for running, re-recording and the run artifacts.

They use `evaluates_step` instead of RubyLLM's `evaluates`: `evaluates` fails `:measured` trials, which criteria without a minimum produce, and these cases start without minimums.

## Prompt Versioning

`Evaluation::Prompt` rows are immutable snapshots, apart from `active` and `activated_at`. New versions come from `Evaluation::PromptImprover` (improved prompts), agent snapshots and the wizard's fork; all three create the row through `Evaluation::PromptCreator`. At creation time, `output_schema` is copied from the associated `Orchestration::Agent`, making the version a complete point-in-time snapshot of the agent's evaluation configuration.

**Activation is explicit.** A new version never goes live by itself. `Prompt#activate!` makes one version `active` and deactivates the others for that agent (a partial unique index on `name WHERE active` enforces one). A version can be activated once it has a completed experiment or was activated before (`Prompt#activatable?`): from the experiment page, the comparison page, or the action column on the Prompts page (the Active column only shows the badge); the Prompts page also deactivates.

**Fallback.** `Evaluation::ActivePromptResolver` serves the active version's `system_prompt` per run. With no active version it returns nil and the agent's own `Orchestration::Agent#prompt` applies; `Prompt.effective_system_prompt_for` (metric suggestion and extraction) follows the same rule. Experiment and comparison pages diff against the active version, or "Agent default" (`Evaluation::AgentDefaultPrompt`) when none is active.

**Deploy.** The migration marks the newest version per agent active, so today's behaviour is unchanged on deploy. Review and deactivate any draft that should not be live.

**Origin.** `PromptCreator` takes a required `origin:` (`Prompt::Origin`) and stores it in `metadata` as `{"origin": {"kind": ..., "source_prompt_id": ..., "source_experiment_id": ...}}` (nil ids omitted). Kinds: `snapshot` (agent snapshot), `fork` (with `source_prompt_id`), `improver` (with `source_experiment_id`). Rows created before this have no origin (`Prompt#origin` is nil, also for unparseable metadata).

**Prompts page.** Columns: Agent, Version, Active badge, Origin, Score, Created, plus Diff and Activate/Deactivate. Score is the weighted overall grade of the version's latest completed experiment (`Evaluation::PromptScoreQuery`, a fixed number of queries), linked to that experiment.

`Evaluation::PromptCreator` queues `Evaluation::PromptAutoEvalJob` after each new version is created. The job triggers a regression experiment only when the agent already has a completed experiment; otherwise it skips.

## Automated Evaluations

`Evaluation::PromptAutoEvalJob` triggers an experiment when a new `Evaluation::Prompt` version is created and the agent already has a completed experiment (it skips otherwise), so a regression in agent performance does not go undetected.

## Model Configuration

| Field | Where | Replaces |
|---|---|---|
| `experiment.sample_model` | `evaluation_experiments` | `DEFAULT_MODEL` env var |
| `experiment.evaluation_model` | `evaluation_experiments` | `JUDGE_LLM_MODEL` env var (`LlmModels.judge`, default `gpt-6-luna`, is the fallback when it is blank or not a judgment model) |
| `EVALUATION_LLM_MODEL` env var | stays as env var | used by `MetricSuggester`, `MetricExtractor`, `SyntheticDatasetJob`, `PromptImprover` — not scoped to a single experiment |

Any of these may be a local model (`ollama/<model>`); see [local_models.md](local_models.md) for the judge, fallback and cost caveats.

## Metrics and Rubrics

Metrics are scoped to agents. You can define rubrics for `Emails::ClassifyAgent` that differ from `Emails::MappingAgent`. Metrics can be activated/deactivated as needed. `MetricSuggester` and `MetricExtractor` use structured output (`with_schema`) and the suggester proposes `kind` and its `levels` or `options`.

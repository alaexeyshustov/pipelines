# ADR 0012: Grade and gate with native RubyLLM evaluation

## Status
Accepted (GH #194; amended by GH #182 and GH #403).

## Context
A hand-rolled JSON-prompted 1–5 judge duplicated capabilities RubyLLM 2.1+ provides natively (`RubyLLM::Judge`, `RubyLLM::Evaluation`). Principle: use RubyLLM primitives where they exist and keep custom code only for gaps.

## Decision
- **Grading:** `Evaluation::Grader` wraps `RubyLLM::Judge` (one call per sample, one question per active `Metric` via `Evaluation::Judge::Questions`). `Metric` defines `kind` (`probability` | `score` | `choice`), `levels`, `minimum` (0..1), and `weight`.
- **Normalized grades:** `GradeNormalizer` maps every answer to `0.0..1.0`; `EvaluationResult` stores `score`, `raw`, `confidence`, and `passed` (`score >= minimum`). Experiment and sample totals use `Evaluation::WeightedGrade` (weighted mean across the agent's metrics including inactive ones, skipping nil averages, deleted metrics, and weights `<= 0`; `SampleGrade` delegates to it). *Known discrepancy (#416):* `Comparison` and `AgentSummaryQuery#fetch_evaluation_stats` still use unweighted `EvaluationResult.overall_average`.
- **Derived justifications:** `Judge` distributions carry no free text; justifications are formatted deterministically from metric, score, closest level/choice, confidence, and distribution (no second LLM pass) for `PromptImprover`.
- **Judge model:** `LlmModels.judge` (`gpt-6-luna`, overridable via `JUDGE_LLM_MODEL`/setting), falling back to RubyLLM's `default_judgment_model` (`jev-latest`) via `Judge::ModelChoice`.
- **Usage & measurements:** Experiments wrap LLM calls in `Evaluation::UsageScope` (`RubyLLM.with_usage_owner(experiment)`). Per-sample cost and latency are plain measurements (no metric kind/weight/pass-fail or gate limits); percentiles run in Ruby (`Evaluation::Percentile`, as SQLite lacks percentile aggregates).
- **Native `RubyLLM::Evaluation`:** Used by `Evaluation::Sampler` (capturing `Evidence`) and the `:eval` regression gate (`spec/evals/**`, opt-in via `EVALS=1`), sharing `Evaluation::DatasetCases`. Production runs keep `SampleJob` fan-out because `RubyLLM::Evaluation.run` is sequential.
- **Monitoring filter:** `config/initializers/ruby_llm_monitoring.rb` filters `report` and `trial` payload keys so live `Report`/`Trial` objects do not recurse on JSON serialization.

## Consequences
- Compare experiments only on the same judge model (probabilities are not cross-model calibrated).
- Gem-facing code is isolated to `lib/evaluation`, `Evaluation::Sampler`, and `sig/shims/ruby_llm_{judge,evaluation,accounting}.rbs`.

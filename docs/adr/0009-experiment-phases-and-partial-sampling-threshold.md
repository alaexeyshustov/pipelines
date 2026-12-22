# ADR 0009: Single running state, one counter, and 80% completion threshold

## Status
Accepted (amended by GH #194; originally four phases `pending -> sampling -> evaluating -> completed`).

## Context
Splitting `sampling` and `evaluating` into separate phases/jobs added a barrier and doubled failure modes without batch-level grading (RubyLLM grades per sample). Failing an entire experiment on one transient LLM/tool timeout is also too brittle.

## Decision
- Experiments move `pending -> running -> completed | failed`. One `Evaluation::SampleJob` per `DatasetSample` runs sampling then grading, so every persisted `Sample` is fully graded (a failed job deletes any half-finished `Sample`).
- `Experiment#pending_samples_count` starts at `dataset_samples.count` and decrements atomically under `with_lock` on success or final give-up. At zero, the last job completes the experiment if `samples.count >= dataset_samples.count * 0.8` (`Experiment::COMPLETION_THRESHOLD`), else fails it.
- Retries: no `retry_on RubyLLM::Error` (RubyLLM retries/falls back itself); one outer retry on transport errors. Every path releases its slot so runs terminate.

## Consequences
- Atomic counter avoids coordinator-job deadline races; progress is `pending_samples_count` vs dataset size.
- 80% is intentionally non-configurable per experiment to keep the wizard and failure contract simple.

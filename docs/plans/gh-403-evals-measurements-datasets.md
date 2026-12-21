# Plan: evaluation measurements, tracked and DB-only datasets (GH #403)

**Status:** PR 1 merged (#408), PR 2 open (#420); PR 3 to 5 not planned yet | **Issue:** #403 | **Decisions:** user, 2026-12-17

This file keeps the handoff decisions and the PR split. PR 3 to 5 are outlines from the issue body; plan each with the planner before starting it.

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
| 2 | Content-addressed gate cassettes and the orphan sweep (design §3) | open, #420 |
| 3 | Dataset files: `DatasetFile`, importer, exporter, rake tasks, migrations, PII guard | not planned |
| 4 | Schema inference and generation-time validity | not planned |
| 5 | Quality report v1 (validity, exact duplicates, discriminative power) | not planned |
| 6 | Later work | not planned |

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

## Open questions for PR 3 (unanswered)

1. Should a synthetic dataset built from production few-shot examples be exportable at all?
2. Should the exporter reject or rewrite local DB ids in inputs?
3. Should an experiment record which samples it ran on?

## Housekeeping

- The #403 issue text still says `evals/support/vcr.rb` already matches on body for the gate; it should say the gate had no committed cassettes.
- `gh issue view` and `gh pr edit` fail on the Projects (classic) GraphQL field. Use `--json` for views and `gh api -X PATCH` for edits.

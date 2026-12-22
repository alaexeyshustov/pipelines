# ADR 0008: Sampler uses real tool calls with write-blocking

## Status
Accepted. Amended by GH #194 (native `RubyLLM::Evaluation`) and [ADR 0018](0018-email-tools-scoped-to-chat.md) (`get_email` scoped to listed ids).

## Context
Pre-recorded tool stubs (`StubbedAgentRun`, `ToolStubRegistry`) required dynamic subclassing and a `DatasetRecord -> ActionRun` link, and could only test replay fidelity rather than tool use against live data.

## Decision
- `Evaluation::Sampler` executes the agent as the `perform` body of a native `RubyLLM::Evaluation` (`evaluator false`) with real read tools; tools with `readonly? == false` are wrapped in no-op subclasses returning a sentinel and logging the blocked call.
- `DatasetSample#expected_tool_calls` stores expected calls directly (seeded from production `ActionRun` history or nil for synthetic inputs). `Evaluation::Grader` ([ADR 0012](0012-native-rubyllm-evaluation.md)) grades captured `Evidence` against `expected_tool_calls` when present.

## Consequences
- Trades deterministic replay for meaningful live-data evaluation; the judge grades tool use structurally (sequence/arguments) rather than result-for-result.
- Write tools cannot mutate production data during sampling via the `readonly?` boundary.

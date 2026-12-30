# Architecture Decision Records

**Numbering:** next = highest ever used + 1. Deleted numbers are never reused. Sandbox ADRs live under [`.sandbox/docs/adr/`](../../.sandbox/docs/adr/) with their own sequence (`sandbox ADR 0001`–`0005`).

## Index

| # | Record | Status |
|---|---|---|
| 0001 | `0001-judge-evaluates-against-run-prompt.md` (deleted in `b368219a`) | `UNKNOWN: ask the author` (still holds / replaced by ADR 0012 / dropped?) |
| 0002 | `0002-wizard-and-experiment-detail-refactor.md` (deleted in `b368219a`) | `UNKNOWN: ask the author` (still holds / replaced / dropped?) |
| 0003 | `0003-extract-agent-resolution-policy.md` (deleted in `b368219a`) | `UNKNOWN: ask the author` (commit `d9421977` says "closes ADR-0003") |
| 0004 | `0004-upstream-schema-index.md` (deleted in `b368219a`) | `UNKNOWN: ask the author` (still holds / replaced / dropped?) |
| 0005 | [Executable action dispatch registry](0005-executable-action-dispatch-registry.md) | Accepted |
| 0006 | `0006-extract-dataset-synthesis-workflow.md` (deleted in `b368219a`) | `UNKNOWN: ask the author` (still holds / replaced / dropped?) |
| 0007 | [IMAP adapter seam & text-part fetching](0007-imap-adapter-seam.md) | Superseded (inheritance) / Accepted (collaborators & GH #304) |
| 0008 | [Sampler uses real tool calls with write-blocking](0008-sampler-real-tool-calls-with-write-blocking.md) | Accepted (amended by 0018) |
| 0009 | [Single running state, one counter, 80% threshold](0009-experiment-phases-and-partial-sampling-threshold.md) | Accepted (amended by GH #194) |
| 0010 | [Extract `Orchestration::ToolResolver` from `Evaluation::Sampler`](0010-tool-resolver-extracted-from-sampler.md) | Accepted (amended by GH #299 & `SamplingGateway`) |
| 0011 | [Enforce layer order with ArchSpec](0011-archspec-layers.md) | Accepted |
| 0012 | [Grade and gate with native RubyLLM evaluation](0012-native-rubyllm-evaluation.md) | Accepted |
| 0013 | [Email ingestion pipeline](0013-email-ingestion-pipeline.md) | Partially superseded by 0023 |
| 0014 | [Embedding model for vector search and semantic dedup](0014-embedding-model.md) | Accepted (amended by GH #257 & 0023) |
| 0015 | [Explicit prompt activation](0015-explicit-prompt-activation.md) | Accepted |
| 0016 | [Content Security Policy](0016-content-security-policy.md) | Accepted |
| 0017 | [Authentication, default deny](0017-authentication-default-deny.md) | Accepted |
| 0018 | [Email tools scoped to messages listed in the chat](0018-email-tools-scoped-to-chat.md) | Accepted |
| 0019 | [Resumable pipeline runs](0019-resumable-pipeline-runs.md) | Accepted (amended by GH #184) |
| 0020 | [Persistence layer for orchestration, result-returning services](0020-persistence-layer-and-service-results.md) | Accepted |
| 0021 | [Single-step pipeline runs](0021-single-step-pipeline-runs.md) | Accepted |
| 0022 | [OpenTelemetry telemetry, content-free](0022-opentelemetry-telemetry.md) | Accepted |
| 0023 | [Ingestion steps in the pipeline](0023-ingestion-steps-in-pipeline.md) | Accepted (numbered 0018 until GH #421) |
| 0024 | [LLM tool sandboxing and untrusted input](0024-llm-tool-sandboxing-and-untrusted-input.md) | Accepted |
| 0025 | [Google OAuth tokens in an encrypted table](0025-google-oauth-tokens-in-an-encrypted-table.md) | Accepted |
| 0026 | [rubydex for agent navigation; `rdx lint` and `dead_code` stay manual](0026-rubydex-for-agents-lint-and-dead-code-manual.md) | Accepted |
| 0027 | [Stored dataset quality report](0027-stored-dataset-quality-report.md) | Accepted |

# Orchestration

Manages definition and execution of multi-agent and service **Pipelines** (`app/models/orchestration/`, `lib/orchestration/`, `app/repositories/orchestration/`).

## Execution Model
- A `Pipeline` has ordered `Steps`; each `Step` is bound to one or more `Actions` through `StepAction` (which holds `input_mapping` and `output_key`). An `Action` is either `agent`-kind (referencing `Orchestration::Agent`) or `service`-kind (referencing an `Orchestration::ServiceRegistry` executor).
- A `PipelineRun` executes enabled `Steps` sequentially; actions within a step run in parallel via `Async::Helpers.with_semaphore`. Execution persists `ActionRun` rows directly under `PipelineRun` (there is no `StepRun` model—only ViewComponents). Versioned prompts live in `Evaluation::Prompt` (`evaluation_prompts`), not `Orchestration`.
- `PipelineRunner` sets fiber-local `Orchestration::Current.pipeline_run` inside each `Async` task so `Orchestration::Heartbeat.beat` reaches the active run.

## Agents, Tools & Untrusted Input ([ADR 0010](adr/0010-tool-resolver-extracted-from-sampler.md), [ADR 0018](adr/0018-email-tools-scoped-to-chat.md), [ADR 0024](adr/0024-llm-tool-sandboxing-and-untrusted-input.md))
- Tool namespaces: `Records`, `Emails`. Only tools registered in `Orchestration::ToolResolver::REGISTRY` can run (`ToolResolver.lookup`; stored names are never constantized). `Agent.available_tools` is pinned equal to `REGISTRY.keys` by spec. Caller-supplied `tool_classes:` bypass the registry (used by `Evaluation::Sampler` write-blocking).
- `RuntimeAgentBuilder#apply_prompt` always prepends `UNTRUSTED_INPUT_PREAMBLE` (and `EmailsClassifier` applies it directly because `ClassifyTool` bypasses the builder). `Emails::HtmlText` (`Nokogiri::HTML5`) strips hidden/zero-font/script/style/comment elements (also feeds `Embeddings::Text`).
- Tool bounds: `Records::TempFileTool` (removed from `EmailsClassifier`; confined to `tmp/agent_scratch/`, regex `/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/`, `File::NOFOLLOW`, 100 KB cap); `Emails::GetTool` (provider check, no `tmp/` cache, 32 KB body cap); `Emails::AddLabelsTool` (atomic rejection of Gmail `TRASH`/`SPAM` and IMAP flags outside `\Flagged`/`\Seen`); `GetTool` & `AddLabelsTool` require ids returned by `ListTool`/`SearchTool` in the same chat (`Emails::MessageScope`, bound per build; legacy `EmailsMapper`/`RecordsStorer`/`RecordsFiller` fail closed); `Interview` exposes `tool_column_names` (read, incl. `id`) vs `tool_writable_column_names` (no `id`); `Executors::Query` validates columns against `tool_column_names`; `SearchSimilarTool` caps queries at 200 chars and escapes LIKE wildcards.

## Service Steps & Email Ingestion ([ADR 0023](adr/0023-ingestion-steps-in-pipeline.md))
- Executors (`lib/orchestration/executors/`) include `Orchestration::Executable` and declare `input_schema(**props)` (checked against `initialize` keywords), optional `output_schema(**props)` (resolved via `PipelineValidator.output_schema_for`), and optional `self.run_hints` (rendered by `Orchestration::RunHints` in the run dialog).
- **Email Ingestion** (`config/pipelines/email_ingestion.json`, generated via `PipelineExporter`; auto-enabled only on initial seed import): 6 synchronous steps passing deduplicated id lists — `EmailsList` -> `EmailsClassify` -> `EmailsEmbed` -> `AttachmentsIngest` -> `DocumentsClassify` -> `DocumentsEmbed`.
  - `EmailsList` outputs `email_ids` as the union of newly stored emails + requested providers' `pending`/`failed` emails + `tagged.without_embedding`, plus per-provider stats (`mode`, counts, `error`). Fails step only if all requested providers fail (storing per-provider JSON in error text).
  - `Email::InboxSync` date window: blank dates use cursor; `date_to` requires `date_from`; `date_to == today` is open-ended; historical ranges never touch cursor or `failed_runs`.
  - `AttachmentsIngest` downloads tagged Gmail/Yahoo emails lacking a `Document`, skips settled failures (`document_extraction_failures`), and passes all `pending`/`failed`/unembedded documents of tagged emails forward.
  - Per-item failures report `failed: [{ "id", "error" }]` without failing the step; re-running retries. If `DocumentsEmbed` duplicate detection raises, the document stays embedded and `Document::DetectDuplicatesJob` is enqueued.
- **Upload / redirect hardening:** `PipelineImportForm` reads `@file.read(MAX_BYTES + 1)` (1 MB) with duck-type upload check; `Document::TextExtractor#docx_xml` bounds reads at `MAX_DOCX_XML_BYTES`; `PipelinesController#toggle` uses `redirect_back_or_to`.

## Stale, Abandoned & Resumable Runs ([ADR 0019](adr/0019-resumable-pipeline-runs.md))
- **Heartbeat:** `Orchestration::Heartbeat.beat` updates `heartbeat_at` (max 1/min) via `#owned_update(token)`. Runs with `COALESCE(heartbeat_at, started_at, created_at)` older than `STALE_AFTER` (10m) stop blocking (`PipelineRun.blocking`).
- **Abandoned sweep:** `Orchestration::FailAbandonedRunsJob` (prod, every 15m) calls `PipelineRunRepository.fail_abandoned` for runs idle > `ABANDONED_AFTER` (1h), failing runs (`finished_at` = last sign of life, resumable) and active `ActionRun`s (`finished_at` = sweep time) in one transaction.
- **Claim & resume:** `PipelineRun.claim(id)` atomically claims `pending` or stale `running` runs when no other run blocks, setting `claim_token`. `PipelineRunner` raises `Busy` (retried 3x by `PipelineRunJob` after `STALE_AFTER + 1.minute`, then dropped) or `Superseded` (discarded). Unhandled errors fail the owned run/active `ActionRun`s (logging secondary `ApplicationRepository::Error` as warning) and re-raise; `Async::Helpers.with_semaphore` stops sibling tasks in `ensure`.
- `StepActionRuns` matches existing `ActionRun`s by `step_action_id`, keeps completed ones, resets incomplete ones in place, skips disabled steps, and fails on missing mapped outputs (`unknown output key`).

## Single-Step Runs ([ADR 0021](adr/0021-single-step-pipeline-runs.md))
- `POST /orchestration/pipelines/:id/run` with `step_id` creates a manual `PipelineRun` with `target_step_id` and `source_pipeline_run_id`.
- First enabled step is always startable; later steps require all `StepAction`s of the previous enabled step to be completed in the latest run's `source_chain` (`Pipeline#startable_step_ids`). `Orchestration::UpstreamOutputs.for(source_run)` merges outputs oldest-to-newest (`StepsRunListComponent` marks other steps "not in this run"). `SchedulerJob` considers only `PipelineRun.full`.

## CLI (`bin/pipeline run`)
`bin/pipeline run --pipeline ID|NAME [--step ID|NAME] [--inline] [key=value ...]` (`Orchestration::Cli::RunCommand`; enforces missing `--pipeline` explicitly due to `dry-cli 1.4.1`).
- All-digit args match ID first then name; multiple matches fail (exit 3). `--inline` runs `PipelineRunner` in-process instead of enqueueing.
- Inputs apply only to the first enabled step and cast via `Orchestration::InitialInputCoercer` (boolean `true/false/1/0` absent=`false`, integer, number, `YYYY-MM-DD`, array `a,b` checked against `items.enum`/`minItems`, string enum; non-String/Array fails coercion). Unknown/hardcoded keys fail (exit 2).
- On a TTY, missing required fields prompt on stderr (blank accepted only for required array without `minItems` -> `[]`; booleans/hardcoded never prompted); non-TTY exits 2.
- Exits: `0` ok, `1` inline failure (or dry-cli parse error), `2` usage/invalid input, `3` not found/ambiguous, `4` refused (disabled/busy/not startable), `130` prompt aborted.

## Evaluation & Usage Hooks
- Evaluation depends on orchestration, never the reverse ([ADR 0011](adr/0011-archspec-layers.md)).
- `Orchestration::SamplingGateway.build` builds agents for `Evaluation::Sampler` (with prompt/model overrides and write-blocking `tool_transform`). `Orchestration.prompt_resolver` is injected by initializer to return active `Evaluation::Prompt`.
- `Orchestration::UsageWorkflow` wraps runs (`workflow_id: "pipeline-run-<id>"`, preserved across resumes) and steps (`workflow_step_id: "step-<id>"`); parallel actions inherit their step. `Orchestration::PipelineRunUsageQuery` aggregates tokens/cost per run and `[run_id, step_id]`.

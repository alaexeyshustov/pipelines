# ADR 0023: Ingestion steps in the pipeline

## Status
Accepted (GH #248; numbered 0018 until GH #421). Partially supersedes [ADR 0013](0013-email-ingestion-pipeline.md) (job chain, error/retry model, rejected per-stage steps) and amends [ADR 0014](0014-embedding-model.md) (embedding trigger for mail/attachments).

## Context
[ADR 0013](0013-email-ingestion-pipeline.md) hid tagging, attachment extraction, and embedding inside background jobs outside the pipeline run, making failures invisible in the dashboard and preventing user-specified date ranges.

## Decision
- **Six-step on-demand pipeline ("Email Ingestion", no cron):** `EmailsList`, `EmailsClassify`, `EmailsEmbed`, `AttachmentsIngest`, `DocumentsClassify`, `DocumentsEmbed` (loaded from `config/pipelines/email_ingestion.json`). Steps run synchronously in `PipelineRunJob` and pass deduplicated record id lists. Step 1 runs providers serially (not `Async`) to keep SQLite `email_sync_cursors` writes serial.
- **Per-item services + executor loops:** `Email::InboxSync`, `Tags::Classify`, `Embeddings::Embed`, and `Document::IngestEmailAttachments` handle one item; executors loop and collect `failed: [{ "id", "error" }]` without failing the step (step 1 fails only if all requested providers fail). Re-running the pipeline is the retry (exception: duplicate-detection failure in `DocumentsEmbed` enqueues `Document::DetectDuplicatesJob`). Shared `ApplicationJob::TRANSPORT_ERRORS` covers remaining jobs.
- **Dates + cursor:** Blank dates resume `Email::SyncCursor`; a date window queries by received date (Gmail epoch seconds to avoid Pacific-time `YYYY/MM/DD`; IMAP `SINCE`/`BEFORE`; Gmail history also watches `labelAdded` for `INBOX`). Historical ranges never mutate the cursor.
- **`classification_status` enum (`pending | tagged | untagged | failed`):** Replaces `tagged_at` on `emails`/`documents`. Plain enum (not AASM) because `force:` and changed Drive files transition between any states. `Tags::ManualTaggingForm` sets `tagged`; removing a manual tag leaves `classification_status` unchanged.
- **Embedding & attachment policy:** Only `tagged` emails and email attachments embed (`Drive` documents always embed via `Document::EmbedJob`). Step 4 ingests both Gmail and Yahoo (part-by-part via `ImapAttachmentReader`, [ADR 0007](0007-imap-adapter-seam.md)) and records permanent/exhausted failures in `document_extraction_failures` (`Document::FailedFiles`). Interview extraction is removed from ingestion (`Interview::ExtractJob` dropped).
- **Heartbeat:** `orchestration_pipeline_runs.heartbeat_at` updates via `Orchestration::Heartbeat.beat` (throttled to 1/min using fiber-local `Orchestration::Current.pipeline_run`); runs idle >10m (`STALE_AFTER`) stop blocking.
- **Service output schemas & run hints:** `Orchestration::Executable.output_schema` + `run_hints` declare executor contracts; `PipelineValidator.output_schema_for` resolves them so `Orchestration::Action` stays free of `ServiceRegistry` ([ADR 0011](0011-archspec-layers.md)).

## Rejected alternatives
- Keeping the ADR 0013 job chain (stages stayed invisible, no date window).
- Immediate per-record job fan-out (#241: deferred; per-item services preserve the option).
- AASM for `classification_status` (arbitrary state transitions needed).

## Consequences
- Every stage's ids and per-item failures appear on the run; failed emails retry on the next run.
- A single fetch/OCR call taking >10m without a heartbeat can make a live run appear stale.

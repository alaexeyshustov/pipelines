# ADR 0013: Email ingestion pipeline

## Status
Accepted (GH #222). Partially superseded by [ADR 0023](0023-ingestion-steps-in-pipeline.md) (which replaced the job chain with a 6-step pipeline and combined date windows with cursors) and GH #304 (Yahoo attachments). Standing decisions: backfill window, `email_sync_cursors`, stale-cursor rescan fallback, and idempotency keys.

## Context
`Email` stores full INBOX messages from Gmail and Yahoo (IMAP). Ingestion needed incremental sync without re-listing entire mailboxes on every run, plus safe recovery from stale cursors and crashes.

## Decision
- **Backfill:** First sync (no cursor) fetches the last 90 days (`Setting "email_backfill_days"`, `EMAIL_BACKFILL_DAYS`, default 90).
- **Stored cursor (`email_sync_cursors`):** One `Email::SyncCursor` row per `[provider, account, mailbox]` (model, not `Setting`, because it advances atomically with sync). Gmail captures profile `historyId` before listing and pages `users.history.list`; IMAP compares `UIDVALIDITY` and runs `UID SEARCH UID last_uid+1:*`, dropping UIDs `<= last_uid` (`*` always matches the last message). Cursor advances only after the batch stores, so crashes re-read rather than skip.
- **Stale-cursor fallback:** Gmail history 404 or changed IMAP `UIDVALIDITY` triggers a 90-day date-window rescan deduped on `provider_message_id`, then resets the cursor (same code path as backfill).
- **Idempotency:** Unique index on `[provider, provider_message_id]`; rescue `ActiveRecord::RecordNotUnique`. Yahoo uses `"<uid_validity>:<uid>"` because IMAP UIDs are unique only within one `UIDVALIDITY`.
- **Orchestration, schedule, errors, and retries:** Superseded by [ADR 0023](0023-ingestion-steps-in-pipeline.md).

## Rejected alternatives
- **Date-window only:** Rescanning N days every run scales with mailbox size, IMAP `SINCE` is day-granular, and missed windows drop mail. Kept only as recovery fallback.

## Consequences
- Steady state is one history/UID query per provider; mail older than the backfill window is only ingested if the window is raised or a date range is requested ([ADR 0023](0023-ingestion-steps-in-pipeline.md)).
- Yahoo `provider_message_id` must be split on `:` anywhere a raw UID is expected.

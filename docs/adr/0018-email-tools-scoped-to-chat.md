# ADR 0018: Email tools are scoped to messages listed in the chat

## Status
Accepted (GH #303; amends [ADR 0008](0008-sampler-real-tool-calls-with-write-blocking.md)).

## Context
Even with provider checks and label denylists ([ADR 0024](0024-llm-tool-sandboxing-and-untrusted-input.md)), a prompt-injected agent could read or relabel arbitrary mail by guessing sequential IMAP UIDs or ids from other folders.

## Decision
- **Per-chat allowlist (`Emails::MessageScope`):** `GetTool` and `AddLabelsTool` accept only message ids returned earlier in the same agent chat by `ListTool` or `SearchTool`, returning `{ error: }` otherwise without calling the provider. Keyed by `(provider, id)` for Gmail and `(provider, mailbox, id)` for Yahoo (case-insensitive `labels.first`, default `INBOX`; exact string id match; mutex-guarded).
- **Binding & fail-closed:** `RuntimeAgentBuilder#apply_tools` calls `Emails::MessageScope.new.bind(tools)` once per build, instantiating classes responding to `self.message_scoped?` (chosen over a mixin for simpler RBS) with `new(message_scope:)`. Tools default to an empty `MessageScope` so unbound callers fail closed. Provider/label validation runs before the scope check to preserve existing error messages.
- **Sampling:** Write-blocked `AddLabelsTool` subclasses inherit the constructor and return their sentinel first; `GetTool` reads during sampling are scoped too.

## Consequences
- Agents (and eval datasets) must list/search before calling `get_email` or `add_labels`; concurrent list + get in one round fails closed.
- Legacy seeded agents (`EmailsMapper`, `RecordsStorer`, `RecordsFiller`) that pass input ids without a listing tool are refused without data migration.
- Scope stops guessed/input ids, not folder traversal via `ListTool`/`SearchTool`.

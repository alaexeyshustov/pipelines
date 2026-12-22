# ADR 0024: LLM tool sandboxing and untrusted input

## Status
Accepted (GH #299; complements [ADR 0010](0010-tool-resolver-extracted-from-sampler.md) and [ADR 0018](0018-email-tools-scoped-to-chat.md)).

## Context
Agents read untrusted email content and invoke tools with filesystem, mailbox, and SQL access. Hardening was needed against path traversal, destructive mailbox actions, prompt injection, and arbitrary column writes/LIKE injection.

## Decision
- **`Records::TempFileTool` (SEC-01):** Kept in the registry for user-configured agents (not deleted) but removed from `EmailsClassifier` (reads untrusted subjects, never needs scratch files, `readonly? = false`). Hardened to `tmp/agent_scratch/` with single-segment filename regex `/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/`, `File::NOFOLLOW`, and 100 KB write cap.
- **`Emails::GetTool` & `AddLabelsTool` (SEC-07):** `GetTool` dropped its `tmp/` file cache (path-traversal surface; `emails` table is the durable store per [ADR 0013](0013-email-ingestion-pipeline.md)) and truncates bodies to 32 KB at the tool boundary only (ingestion keeps full bodies). `AddLabelsTool` rejects Gmail `TRASH`/`SPAM` and allowlists only `\Flagged`/`\Seen` IMAP flags atomically (if any label fails, none apply; no Yahoo folder denylist).
- **Untrusted-input framing (SEC-09):** `UNTRUSTED_INPUT_PREAMBLE` is applied in `RuntimeAgentBuilder#apply_prompt` (covering all agents, active `Evaluation::Prompt`, overrides, and empty prompts without data migration) and directly in `EmailsClassifier` (because `ClassifyTool` bypasses the builder). `Emails::HtmlText` uses `Nokogiri::HTML5` to strip scripts, styles, comments, and hidden/zero-font elements (also feeds `Embeddings::Text`).
- **Database tool bounds (SEC-12):** `Interview` splits `tool_column_names` (readable, includes `id`) from `tool_writable_column_names` (excludes `id`). `Orchestration::Executors::Query` also validates columns against `tool_column_names` because input mappings can come from an upstream agent. `SearchSimilarTool` caps queries at 200 chars, escapes LIKE wildcards (`sanitize_sql_like` + `ESCAPE`), and avoids unescaped reverse `LIKE`.

## Consequences
- Prompt-injected agents cannot traverse `tmp/`, trash/spam Gmail, overwrite `id`, or inject LIKE patterns.
- `ClassifyTool` must keep applying `UNTRUSTED_INPUT_PREAMBLE` directly unless routed through `RuntimeAgentBuilder`.

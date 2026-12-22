# Research: LLM circuit breaker & response caching (GH #319)

Unimplemented design note (checked 2026-12-17 against `ruby_llm 2.2.3`). Do not adopt `ruby_llm-agents`, `stoplight` (Redis/Valkey), or `circuitbox` (unmaintained/Moneta).

## 1. Circuit breaker (recommended, Effort M)
- **Why:** RubyLLM retries 3x with 300s `request_timeout` -> one hung call stalls up to ~20 min/fiber; Mistral OCR outages exhaust `MAX_ATTEMPTS = 3` and permanently settle files.
- **Hook:** `RubyLLM::Support::Instrumentation.subscribe` on `request.ruby_llm` (single choke point for chat/judge/OCR/embed; `# :nodoc:` API so pin with a spec; fallback: AS::Notifications + guards at 4 call sites). Keyed by `payload[:provider]`.
- **State:** `llm_circuits(provider PK, failures, window_started_at, opened_until, last_error)` in shared SQLite DB (not `Rails.cache`, which is per-container `tmp/cache` in prod and `null_store` in test). Atomic `UPDATE`s; fail open on AR error. Defaults: 5 `RubyLLM::Fallback::DEFAULT_ERRORS` in 2m -> 5m cooldown (half-open on next call).
- **Behavior:** Raise `Llm::CircuitOpenError < RubyLLM::ServiceUnavailableError` (triggers chat fallbacks, excluded from `ApplicationJob::TRANSPORT_ERRORS`). Emit `circuit_open.pipelines` (not `*.ruby_llm` to avoid `/monitoring` noise). Add `circuit_open` category in `NormalizeActionRunFailure`; treat as `deferred` (no `record!`) in `IngestEmailAttachments` and `SyncDriveJob`; add `retry_on Llm::CircuitOpenError` in `Document::EmbedJob`.
- **Defer cloud->Ollama fallback:** `Tags::Classifier` (`RubyLLM::Judge`) and OCR lack fallbacks anyway; add chat-agent fallback only after the breaker.
- **Open:** Whether 401/402 (`PaymentRequiredError`/`UnauthorizedError`) should trip a longer cooldown.

## 2. Response caching (defer; shadow digest first, Effort S -> M)
- **Why defer:** No production step sets `temperature`; OCR (checksum), classification (`classification_status`), embeddings (digest), resumed runs (completed `ActionRun`s), and `evals/` (VCR) already deduplicate.
- **Step 1 (S):** Log `sha256(payload)` on `request.ruby_llm` for a week to measure real repeat rate.
- **Step 2 (M, only if justified):** `Llm::ResponseCache.fetch` wrapping only tool-less `Tags::Classifier#judge` and tool-less `ActionExecutor#run_as_agent`. Store parsed domain output in `llm_response_cache_entries` (30d TTL, off in test/evals; key hashes `KEY_VERSION`, scope, model/provider, full instructions/questions, schema, temperature, sorted input, RubyLLM major version). Never fake `ruby_llm_usages` rows; store miss `cost` + `hits` on the entry and `agent_snapshot["cache_hit"] = true`.

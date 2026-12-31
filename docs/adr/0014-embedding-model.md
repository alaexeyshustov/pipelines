# ADR 0014: Embedding model for vector search and semantic dedup

## Status
Accepted (GH #225). Amended by GH #257 (`mistral-embed` in production) and [ADR 0023](0023-ingestion-steps-in-pipeline.md) (ingestion embeds inside pipeline steps for `tagged` mail/attachments only).

## Context
Emails and Documents (English, German, Russian) need dense vectors for KNN search and near-duplicate detection on SQLite (`sqlite-vec`), fitting a ~4 GB RAM dev machine and a shared Hetzner production VM without Ollama.

## Decision
- **Models (1024-dim float32, cosine distance):**
  - Dev/test: local `ollama/qwen3-embedding:0.6b` (Apache-2.0, 32k context, best MTEB multilingual score among <=1B local models: 64.33 vs 61.15 EmbeddingGemma-300m, 59.56 bge-m3; MRL supports later truncation).
  - Production (GH #257): hosted `mistral-embed` (`MISTRAL_API_KEY` already required for OCR; no Ollama on Hetzner). `LlmModels::ModelRef` strips the `ollama/` prefix when storing `embeddings.model` so dev rows stay valid.
  - Per-model client rules: only Qwen3 receives `output_dimension: 1024` and the query-side instruction prefix (`Instruct: ...\nQuery: ...`; dedup compares document-to-document with no prefix). `mistral-embed` returns 1024 dims natively; mismatched dimensions raise `Embeddings::Client::DimensionMismatch`.
- **Storage:** `embeddings.vector` blob column via `neighbor` (`has_neighbors :vector`, `vec_distance_cosine`), replacing raw `vec0` virtual tables (eliminates shadow tables and `sqlite3` CLI extension hacks). Unique on `[embeddable_type, embeddable_id, model]`; skip unchanged text via `content_digest`.
- **No chunking in v1:** One vector per item (`subject + cleaned text`, ~8k token budget, stripping HTML/quotes/signatures) so document-to-document dedup stays simple.
- **Execution:** Email Ingestion embeds `tagged` emails and attachments synchronously in `EmailsEmbed`/`DocumentsEmbed` ([ADR 0023](0023-ingestion-steps-in-pipeline.md)); Drive documents embed via `Document::EmbedJob` from `SyncDriveJob`. Search queries embed synchronously.
- **Dedup (GH #227):** Link and flag pairs with cosine similarity `>= 0.95` (`document_dedup_threshold` / `DOCUMENT_DEDUP_THRESHOLD`) in `document_duplicates` for user confirm/dismiss; never auto-merge/delete; dismissed pairs are never re-flagged.

## Rejected alternatives
- `EmbeddingGemma-300m` (768d, gated Gemma terms), `bge-m3` / `nomic-embed-text-v2-moe` / `granite-embedding-278m` (weaker multilingual or no Russian), `gemini-embedding` / `text-embedding-3-small` (proprietary hosted without existing dev-local story).

## Consequences
- Model switches require re-embedding under the new `model` value, not a schema migration; searches filter on the current model.
- Production and development vectors are separate spaces; `mistral-embed` multilingual quality and dedup threshold need calibration on real data.
- Dataset samples are embedded too (GH #403, [ADR 0027](0027-stored-dataset-quality-report.md)), with the same model per run and the same caveat: development and production vectors are separate spaces, so the realism and near-duplicate thresholds (0.95) are uncalibrated. Production samples are embedded with the current model when the check runs, never reused from another model.

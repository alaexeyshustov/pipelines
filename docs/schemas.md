# Schemas — AI Agent Quick Reference

Schema format is `:sql` (not `:ruby`) because FTS5 virtual tables and their triggers cannot be expressed in the Ruby DSL. Source of truth: `db/structure.sql`.

---

## interviews

One row per company + job_title pair; tracks the full interview lifecycle.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| company | STRING | NO | — | |
| job_title | STRING | NO | — | |
| status | STRING | YES | `"pending_reply"` | See STATUSES below |
| applied_at | DATE | YES | — | |
| rejected_at | DATE | YES | — | |
| first_interview_at | DATE | YES | — | |
| second_interview_at | DATE | YES | — | |
| third_interview_at | DATE | YES | — | |
| fourth_interview_at | DATE | YES | — | |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Indexes:** `[company, job_title]` (unique)

Upserted from `job_application`-tagged emails by `Interviews::EmailExtractor` (match on company + job title, case-insensitive; status only moves forward); `Interview has_many :emails`.

**Model constants:**
```ruby
Interview::STATUSES
# => ["pending_reply", "having_interviews", "rejected", "offer_received"]

Interview::COLUMN_NAMES
# => ["company", "job_title", "status", "applied_at", "rejected_at",
#     "first_interview_at", "second_interview_at",
#     "third_interview_at", "fourth_interview_at"]
```

**Key method:**
```ruby
Interview.as_rows         # => Array of plain hashes, ordered by company, job_title
Interview.as_rows(scope)  # accepts a custom ActiveRecord scope
```

---

## emails

One row per INBOX email, full body kept.

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| provider | STRING | NO | `"gmail"` or `"yahoo"` |
| provider_message_id | STRING | NO | Unique together with `provider` |
| from_address | STRING | NO | |
| to_address | STRING | YES | |
| subject | STRING | YES | |
| date | DATETIME | NO | Indexed |
| body | TEXT | YES | Plain text |
| html_body | TEXT | YES | |
| source_url | STRING | YES | Gmail web link |
| created_at, updated_at | DATETIME | NO | |
| classification_status | STRING | NO | `pending` (default, never classified), `tagged` (has any tagging, manual ones included), `untagged` (classified, nothing assigned) or `failed`. Set by `Tags::Classify` and `Tags::ManualTaggingForm`; indexed with `provider` |
| interview_id | INTEGER | YES | FK `interviews.id` (`ON DELETE SET NULL`, indexed). Set by `Interviews::EmailExtractor`: the Interview this `job_application` email fed. Nothing runs the extractor yet; the Email Ingestion pipeline does not (ADR 0018). `Email belongs_to :interview, optional: true` / `Interview has_many :emails` |

`Email.backfill_days` reads Setting `email_backfill_days` (then ENV `EMAIL_BACKFILL_DAYS`, default 90): the window for a first sync or rescan.

### emails_fts

FTS5 external-content virtual table over `subject`, `body`, `from_address` (rowid = `emails.id`). Insert/update/delete triggers (`emails_fts_ai/_au/_ad`) keep it in sync, including `update_all`/`delete_all`. The FTS5 shadow tables are stripped from `structure.sql` on dump (`lib/tasks/structure.rake`).

```ruby
Email::SearchQuery.call("interview acme", limit: 20).hits
# => [#<data Hit email: Email, rank: -1.2, snippet: "... [[interview]] ...">]  (bm25, best first)
```

Input is split into quoted terms ANDed together, so operators and quotes are plain text.

---

## email_sync_cursors

Where the last sync of one mailbox stopped (ADR 0013). `Email::SyncCursor`; one row per `[provider, account, mailbox]` (unique index).

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| provider | STRING | NO | `gmail` / `yahoo` |
| account | STRING | NO | Mailbox owner (Gmail address, Yahoo username) |
| mailbox | STRING | NO | Default `INBOX` |
| history_id | STRING | YES | Gmail only |
| uid_validity | BIGINT | YES | IMAP only |
| last_uid | BIGINT | YES | IMAP only |
| last_synced_at | DATETIME | YES | |
| last_rescan_at | DATETIME | YES | |
| failed_runs | INTEGER | NO | Consecutive runs with failed messages (default `0`); such a run holds the cursor, and at `MAX_FAILED_RUNS` (3) the cursor moves on anyway; cleared by `advance!`/`reset!` |
| created_at, updated_at | DATETIME | NO | |

```ruby
cursor = Email::SyncCursor.for(provider: "gmail", account: "me@example.com")  # find or build (unsaved = backfill)
cursor.advance!(history_id: "123")   # forward only; stamps last_synced_at
cursor.reset!(history_id: "456")     # after a rescan; may move backwards; stamps last_rescan_at
```

---

## google_oauth_tokens

The Google OAuth token of one grant (ADR 0022). `GoogleOauthToken`, read and written only through `GoogleOauthTokenRepository` (googleauth's token store: `load`, `store`, `delete`).

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| key | STRING | NO | `gmail` or `drive` (the `bin/pipeline setup --providers=` names); unique index |
| token | TEXT | NO | googleauth's token JSON, encrypted (`encrypts :token`) |
| created_at, updated_at | DATETIME | NO | |

`store` is an atomic upsert on `key`: concurrent refreshes leave one row, and the last write wins. A grant is shared by every Gmail connector. A sandbox clone's copy of the database keeps the row, but its token is unreadable there: agents never get `RAILS_MASTER_KEY`.

---

## documents

A pdf/doc(x)/image reduced to extracted text (markdown). Only the text is stored; the original is re-fetched live. `Document`; extraction/ingestion is separate. Taggable (like `Email`, via `Taggable`).

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| title | STRING | NO | |
| mime_type | STRING | NO | |
| text | TEXT | NO | Extracted markdown, default `""` |
| checksum | STRING | NO | Unique; dedup key |
| source | STRING | NO | `"email_attachment"` or `"drive"` |
| source_url | STRING | YES | Drive `webViewLink` / Gmail message link |
| source_ref | JSON | NO | `provider` + `message_id`/`attachment_id` (gmail; yahoo: `message_id` is `"<uid_validity>:<uid>"`, `attachment_id` the IMAP part path) or `drive_file_id` (drive) |
| email_id | FK | YES | `emails.id`, nulled when the email is deleted |
| classification_status | STRING | NO | As on `emails`: `pending` (default), `tagged`, `untagged`, `failed`; indexed. Email attachments are classified by the Email Ingestion pipeline, Drive documents by `Document::TagJob` (queued, and re-queued when pending or failed, by `Document::SyncDriveJob`); a changed Drive file goes back to `pending` |
| created_at, updated_at | DATETIME | NO | |

```ruby
Document.ingest!(attrs)               # idempotent on checksum: returns the existing Document on re-ingest
Document::Download.call(document)     # => File(data:, filename:, mime_type:), fetched live via source_ref
```

`GET /documents/:id/download` streams it. Gmail and Yahoo use `Emails.attachment`; Drive uses `Emails::Adapters::DriveFileFetcher` (minimal Net::HTTP client for Drive v3, `drive.readonly` token from `google_oauth_tokens`, raises `NotConfigured` otherwise).

A file whose text extraction failed (no text, unsupported, provider error) gets no Document row; it is remembered in [document_extraction_failures](#document_extraction_failures).

### documents_fts

FTS5 external-content virtual table over `title`, `text` (rowid = `documents.id`), triggers `documents_fts_ai/_au/_ad`; shadow tables stripped from `structure.sql` on dump.

```ruby
Document::SearchQuery.call("lease rent", limit: 20).hits
# => [#<data Hit document: Document, rank: -1.2, snippet: "... [[rent]] ...">]  (bm25, best first)
```

Shares sanitising and ranking with `Email::SearchQuery` through `FtsSearchable#fts_search`.

## document_extraction_failures

Files whose text extraction failed, remembered (`Document::ExtractionFailure`, loaded once per run by `Document::FailedFiles`) so later runs skip them before the download instead of fetching and OCR-ing them again. Domain layer, no FK.

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| source | STRING | NO | `email_attachment` or `drive` (`Document::SOURCES`) |
| source_key | STRING | NO | Drive: `drive_file_id`. Email: `"<provider>:<message_id>:<filename>:<size>"` (the provider's attachment id is not stable between listings, so it is not part of the key). Unique together with `source` |
| version | STRING | YES | Drive: md5, else modifiedTime (`Document::DriveEntry#version`). Email: nil (attachments never change) |
| filename | STRING | NO | |
| error_class, message | STRING, TEXT | NO, YES | The last failure |
| permanent | BOOLEAN | NO | Default false. True when the extractor judged the bytes (`Document::TextExtractor::Unextractable`: unsupported, too large, unreadable, no text) |
| attempts | INTEGER | NO | Default 1: failures in a row on this `version` |
| created_at, updated_at | DATETIME | NO | `updated_at` is the last failure |

Retry policy (`Document::ExtractionFailure#settled?`):
- A permanent failure is never retried for the same `version`.
- Any other failure (provider or transport error) is retried until `MAX_ATTEMPTS` (3) failures in a row on the same version, then settled; a warning is logged when it settles.
- A Drive file whose version (md5, else modifiedTime) changes is tried again and `attempts` starts over. A later success deletes the row.
- A settled file is skipped silently: the email step logs it at info and does not list it in `failed`; the Drive sync only counts it as `skipped_failed` in the summary. There is no time-based retry.
- Email retry is narrow: only tagged emails with no Document that step 1 lists again are re-ingested, so a transient email failure is retried only in that case.

Manual reset: delete the rows (`Document::ExtractionFailure.where(source: "drive").delete_all`, or one row). Rows of Drive files that were deleted stay until then.

## embeddings

One vector per Email or Document and embedding model (ADR 0014, GH #226). Qwen3-Embedding-0.6B via Ollama in development and test, hosted `mistral-embed` in production (GH #257), 1024 dims, cosine distance, no chunking (`Embeddings::Text` embeds subject/title plus cleaned text, cut at 16k chars).

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| embeddable_type, embeddable_id | STRING, INTEGER | NO | `Email` or `Document`; unique together with `model` |
| model | STRING | NO | `qwen3-embedding:0.6b` or `mistral-embed` (`LlmModels.embedding`: the configured model without its `ollama/` prefix) |
| dimensions | INTEGER | NO | 1024 (`Embeddings::Client::DIMENSIONS`) |
| content_digest | STRING | NO | SHA256 of the embedded text; unchanged text is not re-embedded |
| embedded_at | DATETIME | NO | |
| vector | BLOB | NO | float32 x 1024, read and queried through the [neighbor](https://github.com/ankane/neighbor) gem (`has_neighbors :vector`) |

KNN (`Embedding.nearest`; duplicates use the record method `nearest_neighbors`): `where(embeddable_type:, model:).nearest_neighbors(:vector, vector, distance: "cosine")` orders by sqlite-vec's `vec_distance_cosine` (brute force; `config/initializers/neighbor.rb` loads the extension on every connection). (Earlier versions kept vectors in a vec0 table, `embedding_vectors`.)

```ruby
Embeddings::Embed.call([email, document])        # batched, skips unchanged digests; run by Email::EmbedJob / Document::EmbedJob
Email::SearchQuery.call("rent contract", mode: :semantic)  # or :hybrid (FTS5 + KNN, reciprocal rank fusion)
```

Setup: `EMBEDDING_MODEL` or Setting `embedding_model`, default `ollama/qwen3-embedding:0.6b` (`ollama pull qwen3-embedding:0.6b`; `OLLAMA_API_BASE`, default `http://localhost:11434/v1`). Production sets `EMBEDDING_MODEL=mistral-embed` and `MISTRAL_API_KEY`. Any model must return 1024-dimensional vectors; `Embeddings::Client` raises `DimensionMismatch` otherwise. Only Qwen3 gets `dimensions:` and the query instruction.

## document_duplicates

Near-duplicate candidate pairs of Documents (GH #227), one row per pair in canonical order (`document_id` < `duplicate_id`).

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| document_id, duplicate_id | INTEGER | NO | FK to `documents`; unique together |
| similarity | FLOAT | NO | cosine similarity (1 - distance) at detection |
| status | STRING | NO | `pending` (default), `confirmed`, `dismissed` (Rails enum); a dismissed pair is never re-flagged |

```ruby
Document::DetectDuplicates.call(document)  # flags embedded Documents with similarity >= DocumentDuplicate.threshold
```

Threshold: Setting `document_dedup_threshold`, then ENV `DOCUMENT_DEDUP_THRESHOLD`, default 0.95.

## tags

Fixed top-level tags (not editable in the UI); seeded by `Tag.seed_defaults!`.

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| name | STRING | NO | One of `Tag::NAMES`: medical, job_application, child, subscription, bureaucracy, finance |
| created_at / updated_at | DATETIME | NO | |

**Indexes:** `name` (unique)

---

## subtags

User-extendable subtags of a tag (starter set in `Tag::STARTER_SUBTAGS`); added from the Tags page (`/tags`).

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INTEGER | NO | PK |
| tag_id | INTEGER | NO | FK to `tags` |
| name | STRING | NO | Unique within its tag (`invoice` may exist under several tags) |
| created_at / updated_at | DATETIME | NO | |

**Indexes:** `[tag_id, name]` (unique), `tag_id`

---

## taggings

Polymorphic join: `taggable` (Email or Document) gets tags. Untagged items have no rows.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| taggable_type / taggable_id | STRING / INTEGER | NO | — | Polymorphic owner |
| tag_id | INTEGER | NO | — | FK to `tags` |
| subtag_id | INTEGER | YES | — | FK to `subtags`; must belong to `tag_id` (validation) |
| source | STRING | NO | `"llm"` | `"llm"` or `"manual"` (`Tagging::SOURCES`) |
| confidence | FLOAT | YES | — | LLM tag probability; nil for manual |
| created_at / updated_at | DATETIME | NO | — | |

**Writers:** `Tags::Classifier.call(item)` writes `source: llm` rows (probability as `confidence`) and replaces the item's previous llm rows; `Tags::ManualTaggingForm` writes `source: manual` rows (an llm row for the same tag becomes manual). Manual rows are never changed or removed by the classifier, and a tag that already has one is not judged.

```ruby
Tags::Classifier.call(email_or_document)   # => #<data Result taggings: [Tagging, ...]>
Tag.threshold                              # 0.35; Setting "tagging_threshold" > ENV TAGGING_THRESHOLD > default
```

**Indexes:** `[taggable_type, taggable_id, tag_id]` (unique: one tag per taggable), `tag_id`, `subtag_id`

---

## pipelines

An Orchestration pipeline definition.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| name | STRING | NO | — | |
| description | TEXT | YES | — | |
| model | STRING | YES | — | Pipeline-level model override; when set, overrides action model and agent default |
| cron_expression | STRING | YES | — | Standard 5-field cron expression; nil disables scheduled runs |
| enabled | BOOLEAN | NO | `true` | |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Associations:** `has_many :pipeline_runs` (`dependent: :destroy`, declared before steps so single-step runs go first), `has_many :steps` (ordered by position, `dependent: :destroy`)

---

## steps

An ordered step within a pipeline.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| pipeline_id | INTEGER | NO | — | FK → pipelines |
| name | STRING | NO | — | |
| position | INTEGER | NO | — | Execution order within the pipeline |
| input_mapping | JSON | YES | — | |
| enabled | BOOLEAN | NO | `true` | When false, step is skipped during pipeline execution |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Indexes:** `[pipeline_id, position]` (unique)

**Associations:** `belongs_to :pipeline`, `has_many :step_actions` (ordered by position, `dependent: :destroy`), `has_many :actions` through `step_actions`

---

## actions

A reusable agent configuration.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| name | STRING | NO | — | Human label |
| agent_class | STRING | NO | — | Must be an existing constant inheriting `RubyLLM::Agent` |
| description | TEXT | YES | — | |
| model | STRING | YES | — | LLM model override; nil = use workflow default |
| tools | JSON | YES | — | |
| prompt | TEXT | YES | — | System prompt override |
| params | JSON | YES | — | |
| output_schema | JSON | YES | — | JSON Schema subset; validated after each run. `nil` = no validation |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Associations:** `has_many :step_actions` (`dependent: :restrict_with_error` — cannot delete if referenced)

**Output schema validation:** When `output_schema` is set, `Orchestration::OutputValidator` validates the action run's output after execution. If validation fails, the `ActionRun` is marked `failed` with the error message. Supported JSON Schema keywords: `type` (`object`, `array`, `string`, `number`, `integer`, `boolean`), `properties`, `required`, `items`. For LLM agent actions, the result content is parsed as JSON before storage when the content is valid JSON.

---

## step_actions

Join table linking a step to an action at a specific position.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| step_id | INTEGER | NO | — | FK → steps |
| action_id | INTEGER | NO | — | FK → actions |
| position | INTEGER | NO | — | Execution order within the step |
| params | JSON | YES | — | Per-assignment param overrides |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Indexes:** `[step_id, position]` (unique)

---

## pipeline_runs

A single execution of a pipeline.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| pipeline_id | INTEGER | NO | — | FK → pipelines |
| status | STRING | NO | `"pending"` | See STATUSES below |
| triggered_by | STRING | YES | — | `"manual"` or `"schedule"`; nil allowed |
| started_at | DATETIME | YES | — | |
| heartbeat_at | DATETIME | YES | — | Last sign of life: set by `PipelineRunner` around each step and by the per-item executor loops (`Orchestration::Heartbeat`, at most once a minute) |
| finished_at | DATETIME | YES | — | |
| error | TEXT | YES | — | Set on failure |
| claim_token | STRING | YES | — | Token of the worker that owns the run (`PipelineRun.claim`); only that worker's writes land (`#owned_update`). See [Resuming a run](orchestration.md#resuming-a-run) |
| target_step_id | INTEGER | YES | — | FK → steps (restrict). Set for a single-step run, which runs only that step; nil for a full run. See [Running one step](orchestration.md#running-one-step) |
| source_pipeline_run_id | INTEGER | YES | — | FK → pipeline_runs (nullify). The run whose outputs a single-step run continues from; nil for a full run and for a run of the first step |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Indexes:** `status`, `target_step_id`, `source_pipeline_run_id`

Scopes: `full` (no target step), `single_step`. `#source_chain` lists the source runs oldest to newest, ending with the run itself; `#deletable?` is true for a run that is not in progress and not a completed full run.

A `pending`/`running` run whose `COALESCE(heartbeat_at, started_at, created_at)` is older than `PipelineRun::STALE_AFTER` (10 minutes) is stale: its job is assumed dead, and `PipelineRun.blocking` (used by `Pipeline#run_in_progress?` and `SchedulerJob`) no longer counts it.

**Model constants:**
```ruby
Orchestration::PipelineRun::STATUSES   # => ["pending", "running", "completed", "failed"]
Orchestration::PipelineRun::TRIGGERED_BY # => ["manual", "schedule"]
```

**Associations:** `belongs_to :pipeline`, `has_many :action_runs` (`dependent: :destroy`)

---

## action_runs

A single execution of an action within a pipeline run.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| id | INTEGER | NO | autoincrement | PK |
| pipeline_run_id | INTEGER | NO | — | FK → pipeline_runs |
| step_action_id | INTEGER | NO | — | FK → step_actions |
| status | STRING | NO | `"pending"` | See STATUSES below |
| input | JSON | YES | — | |
| output | JSON | YES | — | |
| error | TEXT | YES | — | Set on failure |
| started_at | DATETIME | YES | — | |
| finished_at | DATETIME | YES | — | |
| created_at | DATETIME | NO | — | |
| updated_at | DATETIME | NO | — | |

**Indexes:** `[pipeline_run_id, step_action_id]` (unique: a resumed run reuses its row per step action), `status`, `step_action_id`, `chat_id`

**Model constants:**
```ruby
Orchestration::ActionRun::STATUSES   # => ["pending", "running", "completed", "failed"]
```

---

## chats / messages / tool_calls / models

Managed by **RubyLLM** (`acts_as_chat` / `acts_as_message` / `acts_as_tool_call` / `acts_as_model`). Stores full LLM conversation history including thinking tokens, token counts, and tool use.

### chats

| Column | Type | Notes |
|---|---|---|
| id | INTEGER | PK |
| model_id | INTEGER | FK → models (nullable) |
| created_at / updated_at | DATETIME | |

### messages

| Column | Type | Notes |
|---|---|---|
| id | INTEGER | PK |
| chat_id | INTEGER | FK → chats |
| model_id | INTEGER | FK → models (nullable) |
| tool_call_id | INTEGER | FK → tool_calls (nullable) |
| role | STRING | `"user"`, `"assistant"`, `"tool"` |
| content | TEXT | Plain text content |
| content_raw | JSON | Raw provider response |
| thinking_text | TEXT | Extended thinking output |
| thinking_signature | TEXT | |
| thinking_tokens | INTEGER | |
| input_tokens | INTEGER | |
| output_tokens | INTEGER | |
| cached_tokens | INTEGER | |
| cache_creation_tokens | INTEGER | |

**Indexes:** `role`, `chat_id`, `model_id`, `tool_call_id`

### tool_calls

| Column | Type | Notes |
|---|---|---|
| id | INTEGER | PK |
| message_id | INTEGER | FK → messages |
| tool_call_id | STRING | Provider-assigned ID (unique) |
| name | STRING | Tool function name |
| thought_signature | TEXT | |
| arguments | JSON | Default: `{}` |

**Indexes:** `tool_call_id` (unique), `name`, `message_id`

### models

| Column | Type | Notes |
|---|---|---|
| id | INTEGER | PK |
| model_id | STRING | Provider model identifier |
| name | STRING | Human name |
| provider | STRING | e.g. `"mistral"`, `"openai"` |
| family | STRING | |
| model_created_at | DATETIME | |
| context_window | INTEGER | |
| max_output_tokens | INTEGER | |
| knowledge_cutoff | DATE | |
| modalities | JSON | Default: `{}` |
| capabilities | JSON | Default: `[]` |
| pricing | JSON | Default: `{}` |
| metadata | JSON | Default: `{}` |

**Indexes:** `[provider, model_id]` (unique), `provider`, `family`

---

## Evaluation tables

Models live in `app/models/evaluation/` (see [evals.md](evals.md)). Scores are normalized 0.0..1.0.

### evaluation_datasets / evaluation_dataset_samples
| Column | Type | Notes |
|---|---|---|
| `evaluation_datasets.name`, `description`, `agent_name` | string/text | `agent_name` nullable |
| `evaluation_dataset_samples.dataset_id` | FK | required |
| `evaluation_dataset_samples.input` | JSON | required; fed to the agent |
| `evaluation_dataset_samples.expected_tool_calls` | JSON | nullable; present when seeded from a production run |
| `evaluation_dataset_samples.source_run_id` | integer | nullable |

### evaluation_prompts
`name` (agent), `version`, `system_prompt`, `user_prompt`, `output_schema` (JSON), `metadata`. Immutable versions. `metadata.origin` records where a version came from: `{"origin": {"kind": "snapshot"|"fork"|"improver", "source_prompt_id"?, "source_experiment_id"?}}` (nil ids omitted); legacy rows have none.

### evaluation_experiments
| Column | Type | Notes |
|---|---|---|
| `dataset_id`, `prompt_id` | FK | `prompt_id` nullable |
| `sample_model`, `evaluation_model` | string | agent model, judge model |
| `status` | string | `pending` (default), `running`, `completed`, `failed` |
| `pending_samples_count` | integer | default 0; the single run counter, decremented by each `SampleJob` |
| `metadata` | text (JSON) | |

### evaluation_samples
`experiment_id`, `dataset_sample_id`, `prompt_id` (FKs), `tool_calls` (JSON: `tool_name`, `arguments`, `result` per call), `output` (text), and the agent's measurements, all nullable (nil on samples stored earlier): `duration_ms` (integer, the whole trial: preparation, building the agent, `agent.ask` and teardown; no judge), `input_tokens` / `output_tokens` (integer, non-cached only), `cost` (decimal(16,10), nil when a succeeded call had no registry price or there were no succeeded calls; failed attempts are not counted). Agent only: includes LLM calls made by the agent's tools; the judge is not included.

### evaluation_metrics
| Column | Type | Notes |
|---|---|---|
| `agent_name`, `name` | string | unique together |
| `description` | text | the judge question / rubric |
| `weight` | decimal | default 1.0; weight in the sample grade |
| `active` | boolean | default true |
| `kind` | string | `probability` (default), `score`, `choice` |
| `levels` | JSON | `score`: array of >= 2 level descriptions; `choice`: `{option => {"description", "value" (0.0..1.0)}}`; optional for `probability` |
| `minimum` | float | nullable, 0.0..1.0; per-metric pass threshold |

### evaluation_evaluation_results
One row per metric per sample.
| Column | Type | Notes |
|---|---|---|
| `experiment_id`, `dataset_sample_id`, `sample_id` | FK | |
| `evaluator_class` | string | `Evaluation::Grader` |
| `score` | float | normalized 0.0..1.0, nullable (unknown) |
| `raw` | JSON | native answer (`to_h`) |
| `confidence` | float | nullable; nil for probabilities |
| `passed` | boolean | nullable; verdict against `Metric#minimum` |

### evaluation_justifications
`evaluation_result_id`, `metric_name`, `justification` (text derived from the native answer).

### ruby_llm_usages (evaluation use)
RubyLLM's usage ledger. `owner_type`/`owner_id` point at the `Evaluation::Experiment` (set by `Evaluation::UsageScope`); `Evaluation::ExperimentUsageQuery` sums tokens and `total_cost` per experiment.

---

## Quick perks

- `Interview.as_rows` returns `Array<Hash<String, String|nil>>` — safe to pass directly to LLM tool responses.
- All `STATUSES` / `TRIGGERED_BY` constants are frozen arrays — use them for validation or display without querying the DB.
- Orchestration objects cascade on destroy: `Pipeline → Steps → StepActions`; `PipelineRun → ActionRuns`. A step that single-step runs target cannot be destroyed (`restrict_with_error`) until those runs are deleted. Actions block deletion if any `StepAction` references them.
- `Chat` → `Message` (has_many), `Message` → `ToolCall` (has_many) — load with `Chat.includes(messages: :tool_calls)` to avoid N+1.
- Schema is loaded via `db/structure.sql`, not `db/schema.rb` — run `rails db:schema:load` (not `rails db:migrate`) on a fresh database.

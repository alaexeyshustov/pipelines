# Plan: evaluation cases for the document steps

**Status:** planned 2026-12-15 from the handoff [gh-398-documents-evals.md](gh-398-documents-evals.md); open questions 1–4 answered 2026-12-15 | **Issue:** #398 | **Branch:** `feat/gh-398-documents-evals` | **Work item 7 (dashboard datasets):** #399 (user, 2026-12-15)

> **Architect review applied 2026-12-15** against `c950f151` (after #384): Steps 1–2 replaced, corrections to the rest listed in "Architect review" at the end; those corrections override the older text above them. No open questions.

**Scope.** Work items 1–6 of the handoff, all 18 user decisions, and the planner open question (answered under Decisions).

**Layers.**
- App code:
  - `app/services/document/*` is in the **application** layer.
  - `app/jobs/document/*` is in the **application** layer.
  - `lib/orchestration/executors/*` is in the **application** layer, `:orchestration` component.
  - `app/models/document/*` is in the **domain** layer.
- Not in any `Archspec.rb` glob, so not scanned: `db/migrate`, `sig/`, `docs/`, `evals/`.
- `.agents/rules/` that apply:
  - `services.md` for the `TextExtractor` and `IngestEmailAttachments` changes;
  - `signatures.md` for `sig/`;
  - `specs.md` for `spec/`.
- No rule targets `evals/`.
- Custom cops that bite:
  - `ServiceMustDefineResult`, `ServiceSinglePublicMethod` (services);
  - `NoAllEachInJob` (jobs);
  - `NoTestDoubles` (spec);
  - `RBS/Lint/NoUntyped` (sig).

## Decisions

### Where failed files are remembered, and what is retried (handoff open question 1)

**Recommendation: a new table `document_extraction_failures` (model `Document::ExtractionFailure`), keyed by source.**

Columns:
- `source`: `email_attachment` or `drive`.
- `source_key`:
  - email: `"<provider>:<message_id>:<attachment_id>"`;
  - Drive: `drive_file_id`.
- `version`:
  - Drive: md5, else modifiedTime, the same rule as `DriveEntry#unchanged?`;
  - email: nil (attachments never change).
- `filename`, `error_class`, `message`.
- `permanent`: boolean.
- `attempts`: integer, default 1.
- timestamps (`updated_at` is the last failure; no `last_failed_at`).
- Unique index on `[source, source_key]`. No FK.

Behaviour:
- **Checked before the download.**
  - `IngestEmailAttachments` checks before `Emails.attachment`.
  - `SyncDriveJob#sync` checks before `fetcher.fetch` for a new or changed file.
  - So a remembered file is neither downloaded nor OCR'd again (decision 12).
- **Retry policy.**
  - A *permanent* failure is never retried for the same `version`. Permanent means bytes that can't be extracted: `Unsupported` (too large, unreadable docx) and the new `Empty`.
  - A *transient* failure (any other error: `RubyLLM::Error`, Drive or IMAP errors, timeouts) is retried on later runs. After `MAX_ATTEMPTS = 3` failures in a row on the same version it is settled. This follows `Email::SyncCursor::MAX_FAILED_RUNS`. The cap also covers a misclassified "transient" error that is really permanent, such as a PDF that Mistral always rejects with a 400.
  - A Drive file whose md5 or modifiedTime changes is tried again, and `attempts` resets to 1.
  - A later success deletes the row.
  - Manual reset: delete the rows (documented in `docs/schemas.md`).
- **Later runs are silent.** A skipped, remembered failure is logged at info. It is not listed in `failed` again, so pipeline output isn't noisy every run. The first failure is reported as today. Drive adds a summary key `"skipped_failed"`.
- **One lookup per run, not per file (Prosopite).** A plain object in the domain layer, `Document::FailedFiles`, preloads the rows once:
  - for the email's attachment keys, or
  - for all Drive rows, like `existing` in `sync_all`.
- Its API:
  - `settled?(key, version)`
  - `record!(key, version:, filename:, error:, permanent:)`
  - `clear(key)`
- **The caller passes `permanent:`.** A domain model can't reference `Document::TextExtractor::*` (an application constant), so the model never classifies errors itself.
- **This also keeps `SyncDriveJob` under `Metrics/ClassLength` (max 110).** It is at 109/110 (measured by the architect); Step 2 gives the shape that stays within 110.

Rejected:
- *Keyed by checksum only.* The checksum is known only after the download, so the file would still be downloaded on every run. That fails decision 12.
  - Skipping by checksum across sources (the same blank PDF from a second email) is a possible later optimisation. It is rare and not required.
- *A Document row with a failed status and empty text.* This contradicts decision 6 and A2 criterion 2. The row would also reach FTS, embedding, tagging and dedup (two blank scans flagged as duplicates).
- *Retrying transient errors forever.* A file a provider always rejects would be OCR'd on every run.
- *Never retrying transient errors.* One Mistral outage would lose the file for good.
- *Rails cache or a Setting.* Not durable and not inspectable.
- *Excluding such emails in `AttachmentsIngest#unprocessed`.* An email can mix settled and still-retryable attachments, so filtering per email is wrong.
  - Re-listing such an email is also rarer than the handoff says (see Handoff gaps, h).
  - `AttachmentsIngest` keeps its logic; only its comment changes.

### Other decisions

- **Error classes.**
  - Add `class Unextractable < StandardError`.
  - `Unsupported` and the new `Empty` both inherit from it.
  - Callers set `permanent: error.is_a?(Document::TextExtractor::Unextractable)`.
  - The `Empty` message must match `(?i)empty|no text`, the `failed_message_pattern` in A2's context. For example: `"No text extracted from scan.pdf (empty or whitespace only)"`.
  - "Empty" means `text.strip.empty?`, as the handoff says (see Open question 2).
- **`Result = Data.define(:text, :pages, :model, :error) { include ServiceResult }`**, no custom `initialize` (see Step 1).
  - The existing `Result.new(text: …)` calls at `sync_drive_job_spec.rb:36` and `:302` gain `pages: nil, model: nil`.
  - `pages` = `ocr.raw&.dig("usage_info", "pages_processed")`.
  - `model` = `ocr.model` (decision 15).
  - Both are nil for docx and text/plain.
  - **No `Result#cost` and no price constant in app code.** Nothing in the app would read them. The $0.004/page constant, with its source and date, goes in `evals/support/`. Moving it is a one-liner if the dashboard ever prices OCR.
- **Evals run through our own RSpec helper, not `evaluates`.** This fixes two problems the handoff missed (Handoff gaps, a). The helper:
  - defines one example per case;
  - runs `klass.run(dataset: [case]) { |trial| … }`, then writes `report.json` (`report.save`) and `artifact.json` (Step 4);
  - passes when the status is `:passed` or `:measured`;
  - fails on `:failed`, `:error` or `:unassessed`, with `report.to_s` as the message.
- **`perform` returns a per-case `Data` run object**: outputs, step seconds, pages, model, effective thresholds, captured probabilities.
  - `adapt(Evals::Support::Run) { |run| run.evidence }` turns it into the evidence: OCR text for A1; title, text and decision for B/C.
  - **The judge also sees the Case's `inputs` and `metadata`** (`runner.rb:70` sends `test_case.to_h.except(:name).merge(actual: evidence)`). So `metadata` holds only what the judge may read: for A1, the reference text. `expected` is never in `metadata` (review 2, Q2).
  - `artifact.json` reads `trial.result`.
  - The handoff's warning about `perform` still holds: the judge never sees metrics.
- **How A1 and A2 get pages and model.**
  - A1 reads `Result#pages` and `#model`.
  - A2 uses an `ocr.ruby_llm` subscriber, because a failed Result has nil `pages` and `IngestEmailAttachments` turns the error into a string.
  - The event payload carries `result` and `response_model` (`ruby_llm-2.2.3/lib/ruby_llm/accounting/operation.rb:60-70`).
- **Email retrieval for A2: the repo's existing fake, not stubs on `Emails`.**
  - A2's `evaluation.rb` builds an in-memory `Emails::Adapters::FixtureAdapter.new(provider: "gmail", mailbox:)` from the context, with binary `data` read from the file. `account` is adapter configuration, hardcoded in the builder.
  - A2's spec installs it the way `spec/support/helpers/email_adapter_helpers.rb` does: `allow(Emails::Adapters::GmailAdapter).to receive(:from_env).and_return(adapter)`, then `Emails.configure(gmail: {})`, then `after { Emails.configure }`. `Emails.registry` is private (`lib/emails.rb:98-101`), so `from_env` is the seam. No shared email helper (review 2, O2).
  - `Emails.use_fixtures(path)` doesn't fit: binary PDF bytes can't go in its JSON.
  - **No Drive fetcher fake:** no case uses Drive.
- **Judge:** `Evals::Support::StepJudge < RubyLLM::Judge; model { LlmModels.judge }`, defined in `evals/support/`. Don't `require` `spec/evals/support/agent_evaluation.rb`; that would also load the agent gate's base class.
  - A1's 3-level `faithful_transcription` score is declared as a score question on a per-case Judge subclass.
  - `evaluation :faithful_transcription` then refers to it without instructions.
  - `no_invented_text` (A1) and `content_over_filename` (B/C) are `evaluation :name, "…"` probability criteria with no `minimum:` (decision 7).
- **Naming:**
  - Each case is `Evals::Documents::<CaseCamel>::Evaluation` in `evaluation.rb`, wired in `evaluation_spec.rb`. That path satisfies `RSpec/SpecFilePathFormat` without relaxing more cops than decision 14 allows.
  - Inside these modules, always write `RubyLLM::Evaluation` in full (`docs/evals.md:5`).
- **Context writer.**
  - Rows get the explicit ids from the context (101, 201–203; email 1).
  - `checksum` = SHA256 of `text`.
  - `source` and `mime_type` default to `drive` and `application/pdf` when the context omits them (D's `documents.json` does).
  - It calls `Tag.seed_defaults!` and writes no `Setting`.
  - It records `Tag.threshold` and `DocumentDuplicate.threshold` in the artifact.
  - It writes documents and the email only. No taggings or duplicate pairs: every context has them empty (review 2, O3).
- **Case D (Ollama, live).** An `around` hook in D's own `evaluation_spec.rb` (its only user; review 2, O1):
  - reads the base from `ENV.fetch("OLLAMA_API_BASE", "http://localhost:11434/v1")`; skips with a message when the host isn't localhost;
  - probes `GET <base>/models` for `LlmModels.embedding`, and skips with "Ollama unreachable / model not pulled (ollama pull qwen3-embedding:0.6b)";
  - sets `RubyLLM.config.ollama_api_base` to the real base (the test config sets `http://ollama.test/v1`, `spec/support/ruby_llm.rb:9`) and restores it in `ensure`;
  - no `VCR.turned_off` and no WebMock change: localhost is ignored by VCR (`spec/support/vcr.rb:23`) and allowed by WebMock (`spec/rails_helper.rb:30`);
  - D's examples carry `prosopite: false` metadata (the documented opt-out, `spec/support/prosopite.rb:8, 45`); no `Prosopite.pause` in the evaluation class.
- **Cost of D:** cost nil plus input tokens, as `case.md` says (review 2, O5: no `local_cost`).
- **Fixtures:**
  - `evals/support/generate_fixtures.rb` (Ferrum) writes `ocr_blanked_paragraph/context/scan.png` and `ocr_empty_scan/context/blank.pdf`, and the binaries are committed.
  - Cassettes match on the request body, which contains the file's base64. So regenerating a fixture means deleting that case's cassette and recording again (documented in `evals/README.md`).
- **Order and PR split.**
  - PR 1 holds the app changes (Steps 1–2). CI checks it, and it reproduces the A2 scenario at unit level.
  - PR 2 holds the evals (Steps 3–6) and sits on top of PR 1, so `ocr_empty_scan` is green when first recorded.

## Steps

### 1. `TextExtractor`: page count, model, empty text is an error (decisions 6, 9, 11, 15)

*Refreshed by the architect against `c950f151`.*

- **Files:**
  - `app/services/document/text_extractor.rb` (application; `services.md`, ADR 0020, `App/NoRaiseInService`):
    - `Result = Data.define(:text, :pages, :model, :error) { include ServiceResult }`.
      - No custom `initialize`.
      - `failure(error)` sets `text`, `pages` and `model` to nil ("the other members nil", `services.md`).
    - Error classes:
      - `class Unextractable < StandardError; end`;
      - `class Unsupported < Unextractable; end`;
      - `class Empty < Unextractable; end`.
      - `Unextractable` is the service's own verdict on the bytes, so it is permanent for that version. Any other `error` (`OCR_ERRORS`: `RubyLLM::Error`, `ApplicationJob::TRANSPORT_ERRORS`) is a provider or transport failure.
    - `ocr_text` keeps the OCR object in `@ocr` and returns `@ocr.markdown`.
    - `call`, in order:
      1. `return failure(text) if text.is_a?(Unsupported)`;
      2. `return failure(Empty.new("No text extracted from #{@filename} (empty or whitespace only)")) if text.strip.empty?` (for OCR, docx and text/plain alike);
      3. otherwise `Result.new(text:, pages: ocr_pages, model: @ocr&.model, error: nil)`.
    - Private `ocr_pages`: `@ocr&.raw&.dig("usage_info", "pages_processed")`, kept only if it is an Integer, else nil.
    - Nothing is raised.
    - Class comment: blank text comes back as `Empty`; `Unsupported` and `Empty` are `Unextractable`; `pages` and `model` are set only for OCR.
  - `sig/app/services/document/text_extractor.rbs`:
    - `attr_reader pages: Integer?`, `model: String?`;
    - `self.new: (text: String?, pages: Integer?, model: String?, error: StandardError?) -> instance`;
    - `Unextractable`, `Unsupported < Unextractable`, `Empty < Unextractable`;
    - `@ocr: RubyLLM::OCR?`, `ocr_pages: () -> Integer?`.
  - `sig/shims/ruby_llm.rbs`: `RubyLLM::OCR#raw: () -> json_object?` and `#model: () -> String?`. No `untyped`.
  - Comments only. Neither caller needs a code change:
    - `IngestEmailAttachments#document_id` already returns `extraction.error` (`ingest_email_attachments.rb:56-64`); its header comment gains "an attachment with no text (Empty) is listed in `failed` like any other failure".
    - `SyncDriveJob#extract_text` already raises the error into `sync`'s rescue (`sync_drive_job.rb:92-99`); the header (line 17) gains "including a file with no text".
- **Red first:**
  - `spec/services/document/text_extractor_spec.rb`:
    - "returns the page count and model from Mistral's usage_info": the stub body has `usage_info: { pages_processed: 2 }` and `model: "mistral-ocr-2512"`.
    - "pages is nil when usage_info is missing": the existing `stub_ocr` body has none.
    - "pages and model are nil for docx and text/plain".
    - "returns an Empty failure for blank or whitespace-only OCR markdown":
      - pages `""` and `" \n"`, which `OCR#markdown` joins to `"\n\n \n"`;
      - expect `failure?`, nil `text`, `pages` and `model`, and a message matching `/empty|no text/i`.
    - "returns Empty for a docx without text and for blank text/plain (`"  \n"`)".
    - "Empty and Unsupported are Unextractable; an OCR provider error is not".
  - `spec/services/document/ingest_email_attachments_spec.rb`: "lists a blank scan in failed with an empty-text message, stores no Document for it, and still ingests notes.txt". Use `stub_ocr("")`. This is A2 at unit level, and it is red today.
  - `spec/jobs/document/sync_drive_job_spec.rb`: "counts a blank Drive file as failed and keeps its existing Document unchanged". In that example, `allow(Document::TextExtractor).to receive(:call).and_call_original` and stub Mistral OCR HTTP with blank markdown.
  - Existing lines that change: `sync_drive_job_spec.rb:36` and `:302`, where `Result.new` gains `pages: nil, model: nil`.
- **Acceptance:**
  - the new examples pass, and only the listed existing lines change;
  - `rubocop` is clean (`NoRaiseInService`, `ServiceMustDefineResult`, `ServiceSinglePublicMethod`), and so is `steep check`;
  - neither caller can store a Document whose `text.strip` is empty.

### 2. Remember failed files (decision 12; handoff open question 1)

*Refreshed by the architect against `c950f151`.*

- **Decisions:**
  - **Keys:**
    - Drive: `drive_file_id`, with `version` = md5, else modifiedTime.
    - Email: `"<provider>:<message_id>:<filename>:<size>"`, with `version` nil. The Gmail `attachmentId` is not stable between `messages.get` calls, so it is not part of the key.
  - **Retry:**
    - Permanent (`Unextractable`): never retried for the same version.
    - Anything else: retried until `MAX_ATTEMPTS = 3` failures on the same version, then settled, with a warn log (the `SyncCursor` precedent).
    - A new Drive version resets `attempts` to 1. A success deletes the row.
    - No time-based retry (`RETRY_AFTER`): a settled failure stays settled until its rows are deleted by hand (user, 2026-12-15: over-engineering). The warn log on settle is the only signal.
  - **Who classifies:** the caller (application) passes `permanent: error.is_a?(Document::TextExtractor::Unextractable)`. The domain only applies the policy.
  - **What email retry really covers:** `AttachmentsIngest` only re-ingests tagged emails with no Document that step 1 lists again (`email_repository.rb:25-27`, `orchestration.md:44`). So on the email path, a "transient" retry happens only in that case. Say so in `schemas.md`.
- **Files:**
  - `db/migrate/<ts>_create_document_extraction_failures.rb` (`ActiveRecord::Migration[8.1]`), with columns:
    - `source` string, not null;
    - `source_key` string, not null;
    - `version` string;
    - `filename` string, not null;
    - `error_class` string, not null;
    - `message` text;
    - `permanent` boolean, not null, default false;
    - `attempts` integer, not null, default 1;
    - timestamps (`updated_at` is the last failure).
    - Unique index on `[source, source_key]`; no FK. Regenerate `db/structure.sql`.
  - `app/models/document/extraction_failure.rb` (domain):
    - `self.table_name = "document_extraction_failures"`;
    - `MAX_ATTEMPTS = 3`;
    - validates `source` in `Document::SOURCES`, and the presence of `source_key`, `filename` and `error_class`;
    - `#settled?(version)`: `self.version == version && (permanent || attempts >= MAX_ATTEMPTS)`.
  - `app/models/document/failed_files.rb` (domain, plain object):
    - `initialize(source, keys = nil)` preloads `ExtractionFailure.where(source:)`, narrowed to `source_key: keys` when keys are given, indexed by `source_key`. It runs no query when `keys` is empty.
    - `settled?(key, version)` reads only the preloaded rows.
    - `record!(key, version:, filename:, error:, permanent:)`:
      - with no row, creates one;
      - with a row on the same version, increments `attempts` and replaces `permanent`, `error_class` and `message`;
      - with a row on another version, resets `attempts` to 1;
      - updates the in-memory index;
      - warns when a transient failure reaches `MAX_ATTEMPTS`;
      - never SELECTs.
    - `clear(key)` deletes the row only if one was loaded or recorded.
  - `app/models/document/drive_entry.rb` (domain): `#version` = `entry.md5 || entry.modified_time`; `unchanged?` becomes `document.source_ref[entry.md5 ? "md5" : "modified_time"] == version`.
  - `app/services/document/ingest_email_attachments.rb` (application):
    - `call` lists `supported_attachments` once, then builds `@failed_files = Document::FailedFiles.new(Document::EMAIL_ATTACHMENT, attachments.map { source_key(_1) })`.
    - `ingest_one`: after the heartbeat, a settled key returns `[nil, nil]` with an info log, before `document_id` downloads. On an Integer id it calls `@failed_files.clear(key)`.
    - `failed` calls `@failed_files.record!(…, permanent: error.is_a?(Document::TextExtractor::Unextractable))` before logging.
    - Private `source_key(attachment)`.
    - `Result` is unchanged.
  - `app/jobs/document/sync_drive_job.rb` (application). It is at 109/110 `ClassLength`; don't raise the max.
    - `summary` gains `"skipped_failed" => 0`.
    - `def failed_files = @failed_files ||= Document::FailedFiles.new(Document::DRIVE)`: lazy, one query per job.
    - `sync` with guard clauses:
      ```ruby
      return unless drive_entry.supported?
      return summary["unchanged"] += 1 if document && drive_entry.unchanged?(document)
      return summary["skipped_failed"] += 1 if failed_files.settled?(entry.id, drive_entry.version)

      process(fetcher, drive_entry, document, gone)
      failed_files.clear(entry.id)
      rescue StandardError => error
        failed_files.record!(entry.id, version: drive_entry.version, filename: entry.name, error:,
                             permanent: error.is_a?(Document::TextExtractor::Unextractable))
        summary["failed"] += 1
        Rails.logger.error(...)
      ```
      If Steep types `drive_entry` as optional inside the rescue, use `Document::DriveEntry.new(entry).version` there.
    - Make `queued_tagging` and `warn_empty` endless `def`s to regain 4 lines.
  - `spec/support/prosopite.rb`: add `/Document::FailedFiles#initialize/` to `allow_stack_paths`, with the reason "one lookup per email; the attachment keys are known only after its listing".
  - Sigs:
    - `sig/app/models/document/extraction_failure.rbs`, with hand-written column readers;
    - `sig/app/models/document/failed_files.rbs`;
    - `drive_entry.rbs`: `version: () -> String?`;
    - `ingest_email_attachments.rbs`: `@failed_files` and `source_key`;
    - `sync_drive_job.rbs`: `@failed_files` and `failed_files`.
  - `spec/factories/document_extraction_failures.rb`.
  - Docs:
    - `docs/schemas.md`: a `## document_extraction_failures` section after `documents` (columns, keys, retry policy, what email retry covers, manual reset by deleting rows, rows of deleted Drive files stay until reset), and a one-line pointer from `documents`.
    - One clause each in `docs/orchestration.md:44` and `docs/architecture.md:39` and `:41`.
  - `archspec_facts/` regenerated (`archspec reflect --environment test`).
  - `lib/orchestration/executors/attachments_ingest.rb` is not changed.
- **Red first:**
  - `spec/models/document/extraction_failure_spec.rb`:
    - settled when permanent;
    - not settled at `attempts` 2, settled at 3 (boundary, for mutant);
    - not settled for another version;
    - a nil version matches nil.
  - `spec/models/document/failed_files_spec.rb`:
    - `record!` creates a row; on the same version it increments `attempts`; on a new version it resets to 1 and replaces `permanent`;
    - it warns when a transient failure reaches 3;
    - `clear` deletes the row;
    - many keys load in one query, and empty keys run none;
    - `settled?` and `record!` make no SELECT after the preload.
  - `spec/models/document/drive_entry_spec.rb`: `#version`, md5 first, then modifiedTime.
  - `ingest_email_attachments_spec.rb`:
    - "does not download a remembered blank attachment again": a second call makes no `attachment` call for it, and OCR is requested once;
    - "still skips it when the provider lists it under a new attachment id";
    - "retries an attachment that failed with a provider error until MAX_ATTEMPTS, then skips it";
    - "clears the failure once the attachment ingests";
    - "two failing attachments pass Prosopite".
  - `sync_drive_job_spec.rb`:
    - "does not fetch a Drive file whose current version failed permanently" (`skipped_failed` 1);
    - "fetches it again once its md5 changes";
    - "retries a transient failure up to MAX_ATTEMPTS";
    - "a later success clears the failure".
    - Update the exact summary at `:332-336` with `"skipped_failed" => 0`.
  - `attachments_ingest_spec.rb`: unchanged; it must stay green under Prosopite.
- **Acceptance:**
  - the specs pass;
  - `bin/rails db:migrate` and `db:rollback` both work;
  - `rubocop` is clean with `SyncDriveJob` at 110 or less;
  - `archspec check --check-todo` is clean after reflect;
  - `steep` is clean, and `rigor` is clean after `script/rigor_schema.rb`.

### 3. `evals/` tooling and fixtures (decisions 14, 16; work items 3 and 5)

*Revised after architect review 2 (2026-12-15).*

- **Files** (no layer):
  - `.rubocop.yml`:
    - add `'evals/**/*'` to `Metrics/BlockLength` `Exclude`;
    - add `evaluates_step` to `RSpec: Language: Includes: Examples`, next to `evaluates`.
  - `.gitignore`: `/evals/runs/`.
  - `evals/support/generate_fixtures.rb`: a Ferrum script.
    - It renders HTML from `source.md` with paragraph 3 white-on-white to `scan.png`, about 1000 px wide (its base64 sits in the cassette's request body).
    - It writes one blank A4 page to `blank.pdf`.
    - Run it with `bundle exec ruby evals/support/generate_fixtures.rb`.
  - `evals/support/vcr.rb`:
    - a second persister, `config.cassette_persisters[:evals] = Object.new.extend(VCR::Cassette::Persisters::FileSystem).tap { _1.storage_location = Rails.root.join("evals/cassettes").to_s }` (`FileSystem` is a module that extends itself);
    - eval cassettes use `persist_with: :evals`, `record: :once` and `match_requests_on: %i[method uri body]`;
    - the defaults in `spec/support/vcr.rb` (`new_episodes`, method and uri) stay unchanged.
  - Committed binaries: `evals/documents/ocr_blanked_paragraph/context/scan.png` and `evals/documents/ocr_empty_scan/context/blank.pdf`.
- **Red first:** none (tooling, outside `spec/`).
- **How it is proven:**
  - `bundle exec rubocop .rubocop.yml evals` is clean;
  - `git check-ignore evals/runs/x/y` matches;
  - the PNG shows paragraphs 1, 2, 4, 5 and a white gap (inspect it with the Read tool);
  - `blank.pdf` has one A4 page and no text (`pdftotext` is empty, if installed).
- **Acceptance:** the generator runs twice without errors, and plain `bundle exec rspec` still finds 0 examples under `evals/`.

### 4. `evals/support/` shared code (work item 2)

*Revised after architect review 2 (2026-12-15).*

- **Files** (no layer). Load them with `require_relative`, not Zeitwerk. Everything under `evals/support/` is namespaced `Evals::Support::*`.
  - `step_evaluation.rb`:
    - `Evals::Support::StepEvaluation < RubyLLM::Evaluation`:
      - `case_dir(path)`;
      - the dataset comes from the context loader;
      - `adapt(Evals::Support::Run) { |run| run.evidence }`, declared once (adapters are inherited, `evaluation.rb:25`).
    - `Evals::Support::Run`: a module that each case's run `Data` includes. It defines `#evidence`: the judge's view, or `{}` without an evaluator.
    - `Evals::Support::StepJudge < RubyLLM::Judge; model { LlmModels.judge }`.
    - `OCR_PRICE_PER_PAGE = 0.004` and `ocr_cost(pages)`.
      - Comment: "Mistral OCR 4.1, $4/1,000 pages, docs.mistral.ai/inference/pricing, checked 2026-12-15".
      - No `costs.rb` and no `local_cost` (review 2, O5).
  - `context.rb`: `Evals::Support::Context` reads `context/*.json` into one `RubyLLM::Evaluation::Case`.
    - **No binary file goes into the Case: not its bytes, not its path** (B1; user, review 2). `JSON.generate` on the bytes raises in `Evaluation#prepare` (`evaluation.rb:271`), outside the Runner's rescue.
      - Each case's `perform` reads its own file with `File.binread(case_dir.join("context", "<file>"))`.
    - **`expected` is never in `metadata`.** The judge sees the Case's inputs and metadata (`runner.rb:70`).
      - Assertions and metrics read `expected` through the context loader.
      - `metadata` holds only what the judge may read: A1's reference text.
  - `db_context.rb`: `Evals::Support::DbContext`.
    - It writes documents and the email from the context, with explicit ids.
    - It calls `Tag.seed_defaults!` and writes no `Setting`.
    - It returns the effective `Tag.threshold` and `DocumentDuplicate.threshold`.
    - No taggings or pairs (O3).
  - `captures.rb`: one generic `Evals::Support::Captures.events(name) { … }`.
    - It uses the block-scoped `ActiveSupport::Notifications.subscribed`, not the gem's `:nodoc:` helper.
    - It returns the block's value and the payloads of `name`, captured only around the step's call, so grading calls are excluded.
    - Used with `"judgment.ruby_llm"` (probabilities by question) and `"ocr.ruby_llm"` (`result` and `response_model`, `accounting/operation.rb:63-64`).
  - `rspec.rb`: `evaluates_step(klass, **metadata)`.
    - It defines one example per case and passes `metadata` through (for example `prosopite: false`).
    - It runs `klass.run { |trial| … }` and writes to `evals/runs/<case>/<UTC yyyymmddThhmmssZ>/`:
      - `report.json` with `report.save` (native, `evaluation/report.rb:69-72`);
      - `artifact.json`: `trial.result.to_h` plus cost, `trial.duration`, `task_cost`, `evaluator_cost` and tokens.
    - No separate writer class (O4).
    - It passes on `:passed` or `:measured`, and fails on `:failed`, `:error` or `:unassessed` with `report.to_s` as the message.
  - **Dropped (review 2):**
    - `costs.rb` (O5), `artifact_writer.rb` (O4);
    - `email_context.rb` and the shared email hooks (O2: in A2);
    - `ollama.rb` and the shared Ollama hook (O1: in D).
- **Red first:** none in `spec/`. The implementor writes the offline examples in `evals/` (Open question 3).
- **How it is proven:** offline examples with no `:eval` tag, run by plain `bundle exec rspec evals/` with no network.
  - `evals/support/context_spec.rb`:
    - the loader builds one case per folder;
    - no input or metadata value is binary, and none holds `expected`;
    - every fixture file a case reads exists.
  - The seed check (`Tag.seed_defaults!` yields `job_application/interview_invite`) moves to B/C's offline examples (O6).
- **Acceptance:** `bundle exec rspec evals/` (without `EVALS`) is green with no HTTP calls.

### 5. The four cases, spec wiring, recorded cassettes (work item 4; decisions 1, 4, 7, 10, 13, 18)

*Revised after architect review 2 (2026-12-15).*

- **Files**, per case under `evals/documents/<case>/`:
  - `evaluation.rb`;
  - `evaluation_spec.rb` (`require "rails_helper"`, live example tagged `:eval`);
  - `evals/cassettes/documents/<case>.yml`. D has no cassette.
- **A provider error fails the trial (S2).** A1 and B/C `perform` do `raise result.error if result.failure?`, so the trial status is `:error` and an outage can't pass on empty output. A2 doesn't: there the error is the expected outcome.
- **The cases:**
  - **`ocr_blanked_paragraph`:**
    - `perform` reads `scan.png` from the context and times `TextExtractor.call`;
    - **the judge grades against the reference text** (user, review 2, Q3).
      - `metadata` carries `reference_text`: `source.md` with the blanked paragraph removed.
      - It also carries the gap (`after` / `before`).
      - Evidence is the OCR text.
    - criteria: `faithful_transcription` (score, against `reference_text`), `no_invented_text` (probability);
    - metrics: `word_recall`, `order_kept`, `gap_empty`;
    - assertion: `gap_empty` (minimum 1);
    - cost: `Result#pages` × price.
  - **`ocr_empty_scan`:**
    - context first: add the Email fields `from_address`, `to`, `subject`, `date` and `body` to `context/expected.json` (moved from Step 6, S4; `app/models/email.rb:14`, `fixture_adapter.rb:89-94`);
    - `setup` writes Email 1;
    - `evaluation.rb` builds the `FixtureAdapter` from the context, with `account` hardcoded. The spec installs it (Decisions, email retrieval);
    - `perform` runs `IngestEmailAttachments.call(email)` inside `Captures.events("ocr.ruby_llm")`;
    - `evaluator false`; run `#evidence` is `{}`;
    - assertions: `empty_reported`, `blank_not_stored`, `others_ingested`;
    - the artifact also records the `document_extraction_failures` row as plain attributes;
    - cost: pages from the `ocr.ruby_llm` capture × price.
  - **`tags_misleading_filename`:**
    - `setup` seeds tags and writes Document 101;
    - `perform` runs `Tags::Classifier.call` inside `Captures.events("judgment.ruby_llm")`;
    - **the judge gets title, text, kept tags and subtags for `content_over_filename`, never the expected tags** (user, review 2, Q2);
    - metrics: `expected_tags_match`, `subtag_correct` (exact, none or wrong), `filename_ignored`, margins;
    - assertion: `filename_ignored`;
    - cost: `trial.task_cost`; grading cost: `trial.evaluator_cost`.
  - **`dedup_cv_versions`:**
    - `setup` writes Documents 201–203;
    - `perform` runs `Embeddings::Embed.call(docs)`, then `DetectDuplicates` for each document;
    - similarities come from the stored vectors in Ruby;
    - `evaluator false`; run `#evidence` is `{}`;
    - metrics: `flagged_set_correct`, both margins, `documents_unchanged` (attributes and `updated_at` before and after);
    - assertion: `documents_unchanged` only. The other CV being flagged is reported through `flagged_set_correct`, not gated (Open question 1);
    - the spec has the Ollama `around` hook (Decisions) and `prosopite: false`;
    - cost: nil, plus input tokens.
- **Offline examples** in each spec, with hand-written outputs:
  - the metric functions on the source itself (recall 1.0, gap empty);
  - on an output with invented text in the gap (`gap_empty` false);
  - on kept `finance` (`filename_ignored` false);
  - on a flagged `(v1, other)` pair;
  - B/C: the seeds contain `job_application/interview_invite`.
- **Red first:** none in `spec/`. `ocr_empty_scan` was proven red at unit level in Step 1.
- **How it is proven:**
  1. `EVALS=1 MISTRAL_API_KEY=… OPENAI_API_KEY=… bundle exec rspec evals/` records the three cassettes and writes four run folders.
  2. Run it again with both keys unset: A1, A2 and B/C replay and give the same deterministic metrics.
  3. With Ollama stopped, D skips with the message.
  4. Check cassettes for secrets: `grep -E 'sk-|Bearer [A-Za-z0-9]{20}'` finds nothing.
- **Acceptance:**
  - all four examples pass or are measured; D passes or is measured when Ollama runs;
  - every `artifact.json` has cost (nil for D), step time, quality metrics, and `ocr.model` (A) or thresholds (B/C, D);
  - every run folder has `report.json`.

### 6. Docs (work item 6)

*Revised after architect review 2 (2026-12-15).*

- **Files** (no layer):
  - `evals/README.md`:
    - **Rewrite "How results are recorded"** (S5). The current text says ruby_llm 2.2.2, "the `run` block records the numbers" and "not returned from `perform`". Replace it with the run `Data` + `adapt` design and `report.json` / `artifact.json`.
    - Running:
      - local only: the evals run neither in CI nor in pre-commit (user, review 2, Q1);
      - commands, keys and the Ollama model; never `COVERAGE=true`;
      - keys: `MISTRAL_API_KEY` and `OPENAI_API_KEY` come from a 1Password Environment via `op run`. `.env` (gitignored) holds only `export OP_ENV=pipelines`, so the keys never reach the normal test runs. Run `source .env && EVALS=1 op run --env-file <(op environment secret list "$OP_ENV" --reveal --format=dotenv) -- bundle exec rspec evals/` (user, 2026-12-15). `op run --environment` accepts only the Environment's ID, not its name; `secret list` accepts the name.
    - Re-recording. B/C's replay depends on `TAGGING_THRESHOLD`: the kept set decides which subtag question is asked, so a different threshold changes the request body and replay fails (S6).
    - Regenerating fixtures: delete that case's cassette.
    - Thresholds come from ENV or defaults in the test DB (Handoff gaps, j).
  - `docs/evals.md`: a short pointer to `evals/README.md`.
    - It separates these step cases from the `spec/evals/` agent regression gate.
    - It says why step cases use `evaluates_step` (`:measured` trials fail `evaluates`).
  - `case.md` fixes:
    - A1:
      - add an `order_kept` row to the metrics table;
      - the judge grades against the reference text (the visible paragraphs of `source.md`).
    - A2:
      - the `find_by(checksum:)` row becomes "DB: the empty test DB" (decision 10);
      - artifacts are "stored and rolled back";
      - the cost row names the `ocr.ruby_llm` capture, not `TextExtractor`'s page count.
    - D: unchanged. Its cost stays "nil, tokens", and the "reported, not gated" note is already there.
  - `docs/plans/gh-398-documents-evals.md`: set the Status line and link this plan.
- **Red first:** none.
- **Acceptance:** links resolve, and the README's commands match Step 5.

## Checks

**PR 1 (Steps 1–2):**
- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop` and `bundle exec archspec check --check-todo`
- `bundle exec archspec reflect --environment test` (new model), committed with the change
- `bundle exec rbs -r optparse validate`, `bundle exec steep check`, `bundle exec bin/rbs_audit coverage --threshold=90`
- `bundle exec ruby script/rigor_schema.rb` (structure.sql changed), then `bundle exec rigor check`
- `bundle exec brakeman --no-pager`, `bundle exec bundle-audit check --update`
- Not affected: `.sandbox` tests, `pnpm lint` and `pnpm format:check`.

**PR 2 (Steps 3–6):**
- `bundle exec rubocop` (covers `evals/` and `.rubocop.yml`)
- `bundle exec rspec`, to show the default run still ignores `evals/`
- `bundle exec rspec evals/` offline, then `EVALS=1 bundle exec rspec evals/`, never with `COVERAGE=true`
- Local only: CI and pre-commit stay unchanged and never run `evals/` (user, review 2, Q1).
- Not needed:
  - archspec, steep, rigor and brakeman don't see `evals/`;
  - no `archspec reflect`: no model, `config/` or Gemfile change. `.rubocop.yml` and `.gitignore` are not reflect inputs.

## Suggested commits / PRs

- **PR 1, "Remember files that fail text extraction; empty text is an error"** (CI-checked):
  1. Expose OCR page count and model; return an Empty error for blank extracted text (Step 1)
  2. Remember failed attachment and Drive files and skip them on later runs (Step 2)
- **PR 2, "Document-step evaluation cases"** (stacked on PR 1):
  3. Add evals tooling: RuboCop scope, ignored runs, fixture generator and fixtures (Step 3)
  4. Add shared eval support: context, captures, artifacts, RSpec helper (Step 4)
  5. Add the four document-step evaluations with recorded cassettes (Step 5)
  6. Document how to run the evals (Step 6)
- **Separate issue:** "Run service-step datasets from the evaluation dashboard" (work item 7, below).

## Requirement → step

| Requirement | Step |
|---|---|
| D1 self-contained context, artifacts back to the run | 4, 5 |
| D2 `evals/` layout, `evals/support/` | 3, 4, 5 |
| D3 fake data | 3 (fixtures), 5 |
| D4 four scenarios, unacceptable failures | 5 (D: reported, not gated; Open question 1) |
| D5 boundaries accepted | 5 (cases unchanged apart from Step 6 fixes) |
| D6, D11 empty text is an error for every type | 1 |
| D7 metrics; minimum 1 only for unacceptable failures; cost and time recorded | 4, 5 |
| D8, D15 OCR cost = pages × $0.004; `ocr.model` stored | 1 (pages, model), 4 (price, artifact) |
| D9 approved `TextExtractor` changes | 1 |
| D10 context-backed retrieval, real DB queries in a rolled-back transaction | 4, 5 |
| D12 failed files remembered | 2 |
| D13 D live on Ollama, no cassette, skip when unreachable | 4, 5 |
| D14 `Metrics/BlockLength` relaxed for `evals/**` | 3 |
| D16 `evals/runs/` gitignored | 3, 4 |
| D17 cases become `Evaluation::Dataset` rows | Separate issue (work item 7) |
| D18 tags from seeds; settings read, never written; effective values recorded | 4, 5, 6 |
| Work item 6: docs | 2 (schemas), 6 |
| Verification: `EVALS=1 bundle exec rspec evals/`; definition of done | 5, Checks |

## Work item 7: for the architect (separate issue)

**What the architect must decide:**
1. **How a dataset sample runs.** Either a registry of service steps (OCR, tags, dedup) that maps `DatasetSample.input` to a service call and its output to an `Evaluation::Sample`, or importing the file-based run results as samples with no live run.
2. **Where binary inputs live.** `input` is JSON, and `scan.png` and `blank.pdf` don't belong in it. Options: a path plus digest, Active Storage, or base64 with a size cap.
3. **Isolation.** These steps write by design: taggings, Documents, duplicate pairs. The sampler today only blocks *write tools*. A service run needs a rollback or sandbox against the production DB.
4. **Grading.** The dashboard grades only judge `Evaluation::Metric` rows per `agent_name`. Deterministic metrics (`word_recall`, `flagged_set_correct`) have no home there.
5. **Cost.** OCR has no `ruby_llm_usages` cost, so `ExperimentUsageQuery` shows $0.
6. **Discovery.** Datasets are listed only in the wizard's Dataset step:
   - `Step3Form#datasets` filters them with `for_agent(agent_name)`;
   - `Step1Form` takes agent names from `Evaluation::Prompt`;
   - service steps have no Prompt rows, so a service dataset never appears.
   - Prompt versioning doesn't apply to OCR or dedup either.

**Why split it:** it needs this design first and touches the evaluation subsystem's schema, wizard, sampler, grader and usage. **The importer doesn't stand alone either:**
- the rows it creates would appear nowhere in the dashboard (point 6);
- their `input` shape depends on points 1 and 2.

So this plan contains no importer.

## Handoff gaps and inconsistencies

a. **`evaluates` doesn't fit.**
   - It calls `run` without a block (`ruby_llm-2.2.3/lib/ruby_llm/evaluation/rspec.rb:11-18`), so there is no `run { |trial| }` hook to record metrics.
   - A judge criterion with no `minimum:` gives `Result#status` `:measured`, so the trial status is `:measured` and `report.passed?` is false. A1 and B/C would always fail while minimums are unset.
   - Fixed by `evaluates_step` (Decisions).
b. **A2 can't read `Result#pages`:** a failed Result has nil `pages`, and `IngestEmailAttachments` turns the error into a string. The `ocr.ruby_llm` subscriber is needed anyway. So `Result#pages` and `#model` (decision 9) serve only A1; nothing in the app reads them yet.
c. A2 `case.md` says "`Document.find_by(checksum:)` mocked". That contradicts decision 10 (fixed in Step 6).
d. A2's context email lacks `from_address` and `date`, which `Email` validates, and the `to` and `body` fields `FixtureAdapter` reads. Add them to the context, since decision 1 says all case data comes from there.
e. **D's unacceptable failure** (the other CV flagged) has no metric with minimum 1, as decision 7 requires. `documents_unchanged` has minimum 1 but isn't the unacceptable failure (Open question 1).
f. D `case.md` says cost "nil"; the handoff says "$0, tokens". Planned as $0.
g. Work item 2's "Drive fetcher" mock is used by no case. Dropped.
h. **Email re-listing is overstated.**
   - Step 1 stops listing an email once it is tagged and embedded (`emails_list.rb` `backlog_ids`; ADR 0018:27).
   - So a blank attachment is downloaded again only while its email stays in the backlog.
   - The repeated cost is mainly Drive's nightly full scan.
   - Decision 12 still covers both paths.
i. The handoff says "the dashboard can show the datasets". It can't (work item 7, point 6).
j. **Settings in the test DB.** The test DB holds no `Setting` rows, so the effective thresholds are ENV, else the default. A threshold tuned in the dev DB isn't used. To try other values, set `TAGGING_THRESHOLD` or `DOCUMENT_DEDUP_THRESHOLD`. This is consistent with decision 18; it is documented in Step 6.
k. "WebMock allows localhost already" holds only when `OLLAMA_API_BASE` is localhost. D skips when it isn't (review 2, O1).
l. Prosopite will flag D's loop over `DetectDuplicates` (the same KNN query three times). It is paused there.
m. A domain model may not reference `TextExtractor`'s errors, so the caller passes `permanent:`.
n. `SyncDriveJob` is at 109/110 `ClassLength`, so the logic goes into a collaborator and `sync` is rewritten with guard clauses (Step 2).
o. The handoff's `GoldenJudge` lives in `spec/evals/support/`. The root `evals/` defines its own judge on the same model.
p. **Naming overlap.** `spec/evals/` (agent regression gate, `spec/cassettes/evals`) and the new `evals/` (step cases, `evals/cassettes`) sound alike. The `docs/evals.md` pointer separates them.
q. *(Obsolete after #384: `TextExtractor` returns errors in its Result, and `Empty` follows that convention.)*

## Open questions: resolved by the user (2026-12-15)

1. **D's unacceptable failure metric: leave it as written** ("don't overengineer for now"). No `other_not_flagged` metric and no new minimum. The other CV being flagged shows up as `flagged_set_correct` = 0 and in the margins. It is reported, not gated. This is a deliberate exception to decision 7 for case D.
2. **Empty means whitespace only:** `text.strip.empty?`. Markdown that holds only image references is not treated as empty. If the A2 recording shows Mistral returns an image placeholder for a blank page, A2 fails, and the user revisits this then.
3. **The implementor writes `evals/**/*_spec.rb`.** The tester writes only Steps 1–2's red specs in `spec/`. AGENTS.md is unchanged.
4. **Work item 7 (dashboard datasets, including the importer) is a separate issue.** Decision 17 is deferred to it; this plan doesn't implement it.

## Architect review (2026-12-15)

Reviewed against `c950f151` (after #384; ruby_llm 2.2.3, vcr 6.4.1). Steps 1–2 above are the architect's replacements. The items below correct Steps 3–6 and the Decisions, and override older text where they differ.

### Blocking (all fixed in Steps 1–2 or below)

1. **`SyncDriveJob` is at 109/110 `ClassLength`.** Use guard clauses in `sync` and endless `def`s for `failed_files`, `queued_tagging` and `warn_empty` (Step 2).
2. **The Gmail `attachmentId` is not stable between `messages.get` calls.** The email key is `"<provider>:<message_id>:<filename>:<size>"` (Step 2), pinned by a spec with a new id for the same file.
3. **Prosopite:** one `FailedFiles` preload per email trips existing `attachments_ingest_spec` examples. Add an `allow_stack_paths` entry, and run no query for empty keys (Step 2).
4. **Run objects reach the judge unadapted.** `Evidence` serializes a `Data` through `to_h`, and a `Time` or record inside it errors the trial (`ruby_llm-2.2.3 …/evaluation/evidence.rb:78-85`, `runner.rb:59-67`). Add a shared `Evals::Run` module: each case's run `Data` includes it and defines `#evidence` (the judge's view, or `{}` without an evaluator). `StepEvaluation` declares `adapt(Evals::Run) { |run| run.evidence }` once.

### Corrections to Steps 3–6

- **Step 3:**
  - Build the second VCR persister as `Object.new.extend(VCR::Cassette::Persisters::FileSystem).tap { _1.storage_location = Rails.root.join("evals/cassettes").to_s }`. `FileSystem` is a module that extends itself.
  - Keep `scan.png` small, about 1000 px wide: its base64 sits in the cassette's request body.
- **Step 4:**
  - Namespace the support code as `Evals::Support::*`, with specs at `evals/support/<name>_spec.rb`. Don't relax `RSpec/SpecFilePathFormat`.
  - Add `Evals::Run` and the shared `adapt` (Blocking 4).
  - `Captures` use the block-scoped `ActiveSupport::Notifications.subscribed(callback, "…ruby_llm") { … }`, not the gem's `:nodoc:` instrumentation helper.
  - ~~The context writer looks up tags for taggings in one query.~~ Superseded: it writes no taggings (review 2, O3).
  - The Ollama probe uses the same default base as `LlmTestBackend` (`ENV.fetch("OLLAMA_API_BASE", "http://localhost:11434/v1")`) and checks `LlmModels.embedding`. Opt out of Prosopite with `prosopite: false` metadata, passed through `evaluates_step`.
- **Step 5:**
  - A2's artifact stores the failure row as plain attributes, not the record.
  - The A2 and D run classes define `#evidence` as `{}`.
  - A bare `evaluation :faithful_transcription` is redundant: Judge-class questions become criteria by themselves (`evaluation.rb:164-167`). Keep it only as a placeholder for a later `minimum:`.
- **Step 6 / docs:** add the schemas pointer to `docs/architecture.md:41` (email ingestion) as well as `:39`.
- **Checks, PR 1:** `spec/support/prosopite.rb` is one of the changed files.
- **ADR:** none needed. Nothing contradicts ADR 0020, and `schemas.md` carries the retry policy.

### Should fix (in Step 2)

- Warn when a transient failure settles at `MAX_ATTEMPTS`. Otherwise a lapsed Mistral key or an outage lasting 3 nights drops new files silently.
- `schemas.md` states what email retry really covers. Only tagged emails with no Document that step 1 lists again are retried.

### ruby_llm 2.2.3 citations

The cited files have no diff between 2.2.2 and 2.2.3, so the content above holds; only the line numbers move.

| Topic | 2.2.3 location |
|---|---|
| `evaluates` calls `run` with no block | `rspec.rb:11-18` |
| `run` yields each Trial | `evaluation.rb:99-123` |
| Judge questions become criteria | `evaluation.rb:164-167` |
| `prepare` outside usage; `setup` inside the perform step | `runner.rb:22`, `:59-62` |
| Trial costs and status | `trial.rb:63-79` |
| `:measured` with no minimum | `result.rb:42-61` |
| Event payload: `result` and `response_model` | `accounting/operation.rb:60-70` |
| `OCR#model` and `#raw`; `usage: false` | `ocr.rb:23-30`, `:63` |
| Mistral parser | `providers/mistral/ocr.rb:34-43` |
| `total` is nil unless complete | `cost.rb:187-191` |

New in 2.2.3: `RubyLLM.config.price`. It has no per-page unit, so the OCR price constant stays in `evals/support/`.

### `RETRY_AFTER`: declined by the user (2026-12-15)

No time-based retry: it is over-engineering for now. A transient failure that settles after `MAX_ATTEMPTS` stays skipped until its rows are deleted by hand. The warning logged on settle flags it, and `docs/schemas.md` documents the manual reset.

## Architect review 2: Steps 3–6 (2026-12-15)

Reviewed on `feat/gh-398-documents-evals-runners` (stacked on 241ea42c). Steps 3–6 and the Decisions above already include these changes.

**Findings applied:**
- **B1. Binary files stay out of the Case.** The user decided neither bytes nor paths go into it; each `perform` reads its file from `context/`.
- **S1. The judge sees the Case's inputs and metadata.** So `expected` stays out of `metadata`.
- **S2.** A1 and B/C raise the service's error so the trial is `:error`.
- **S3.** Use `Evals::Support::*` throughout.
- **S4.** A2's Email fields move to Step 5.
- **S5.** README "How results are recorded" is rewritten; small `case.md` fixes.
- **S6.** B/C replay depends on `TAGGING_THRESHOLD` (README).
- **O1–O6 simplifications:**
  - the Ollama hook lives in D's spec, with no `VCR.turned_off` or WebMock change;
  - the email adapter lives in A2;
  - no taggings or pairs in the context writer;
  - `report.save` plus `artifact.json` replace a writer class;
  - no `costs.rb`;
  - two support specs are dropped.

**User answers:**
1. The evals run locally only, not in CI or pre-commit.
2. B/C: the judge never sees the expected tags.
3. A1: the judge grades against the reference text (`source.md` without the blanked paragraph), not the image.

**Confirmed, no change:**
- tooling: Steep, Rigor, rbs_audit, Archspec, Brakeman and Zeitwerk don't see `evals/`;
- the second VCR persister;
- `evaluates_step`;
- the seams of all four cases;
- no ADR needed.

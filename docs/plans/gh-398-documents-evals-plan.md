# Plan: evaluation cases for the document steps

**Status:** planned 2026-12-15 from the handoff [gh-398-documents-evals.md](gh-398-documents-evals.md); open questions 1–4 answered 2026-12-15 | **Issue:** #398 | **Branch:** `feat/gh-398-documents-evals` | **Work item 7 (dashboard datasets):** #399 (user, 2026-12-15)

> **Refresh before implementing (main moved, 2026-12-15).** This plan was written against `d1304b9f`. The branch starts from a newer `main`, and #384 (gh-230, "persistence and service results") changed code the plan relies on:
> - `Document::TextExtractor` no longer raises. It returns `Result(:text, :error)` (with `ServiceResult`), and `Unsupported`, OCR provider and transport errors come back as `error` with nil text.
> - `IngestEmailAttachments` reads `extraction.error`. `Tags::Classifier` also returns `Result(:taggings, :error)`. `SyncDriveJob`, `AttachmentsIngest`, `DocumentsEmbed` and `per_record.rb` changed too.
> - Gems: ruby_llm 2.2.2 → 2.2.3, vcr 6.4.0 → 6.4.1. Citations of gem source below refer to 2.2.2.
>
> Consequences:
> - Step 1's "raise `Empty`" becomes "return an `Empty` error in the Result", following the new convention and `services.md`. Handoff gap q no longer applies.
> - Step 2's error classification (`permanent:`) and the hooks in `IngestEmailAttachments` and `SyncDriveJob` must be re-derived from the new code.
> - Re-check the gem citations against 2.2.3.
>
> The architect (or a planner re-run) updates Steps 1–2 before the tester starts.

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
- `last_failed_at`, timestamps.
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
- **This also keeps `SyncDriveJob` under `Metrics/ClassLength` (max 110).** It is at about 104 code lines now. The logic lives in `FailedFiles` and `DriveEntry#version`, and the job gains about 5 lines.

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
- **`Result = Data.define(:text, :pages, :model)`**, with a keyword `initialize` that defaults `pages:` and `model:` to nil.
  - The existing `Result.new(text: …)` calls in `sync_drive_job_spec.rb` keep working.
  - `pages` = `ocr.raw&.dig("usage_info", "pages_processed")`.
  - `model` = `ocr.model` (decision 15).
  - Both are nil for docx and text/plain.
  - **No `Result#cost` and no price constant in app code.** Nothing in the app would read them. The $0.004/page constant, with its source and date, goes in `evals/support/`. Moving it is a one-liner if the dashboard ever prices OCR.
- **Evals run through our own RSpec helper, not `evaluates`.** This fixes two problems the handoff missed (Handoff gaps, a). The helper:
  - defines one example per case;
  - runs `klass.run(dataset: [case]) { |trial| Evals::ArtifactWriter.write(klass, trial) }`;
  - passes when the status is `:passed` or `:measured`;
  - fails on `:failed`, `:error` or `:unassessed`, with `report.to_s` as the message.
- **`perform` returns a per-case `Data` run object**: outputs, step seconds, pages, model, effective thresholds, captured probabilities.
  - `adapt RunClass { … }` gives the judge only the evidence it should read: OCR text for A1; title, text and decision for B/C.
  - The artifact writer reads `trial.result`.
  - The handoff's warning about `perform` still holds: the judge never sees metrics.
- **How A1 and A2 get pages and model.**
  - A1 reads `Result#pages` and `#model`.
  - A2 uses an `ocr.ruby_llm` subscriber, because its extraction raises, so it never gets a `Result`, and the service turns the error into a string.
  - The event payload carries `result` and `response_model` (`ruby_llm-2.2.2/lib/ruby_llm/accounting/operation.rb`, `report`).
- **Email retrieval for A2: the repo's existing fake, not stubs on `Emails`.**
  - Build an in-memory `Emails::Adapters::FixtureAdapter.new(provider: "gmail", mailbox:)` from the context, with binary `data` read from the file.
  - Install it the way `spec/support/helpers/email_adapter_helpers.rb` does: `allow(Emails::Adapters::GmailAdapter).to receive(:from_env).and_return(adapter)`, then `Emails.configure(gmail: {})`, then `after { Emails.configure }`.
  - `Emails.use_fixtures(path)` doesn't fit: binary PDF bytes can't go in its JSON.
  - **No Drive fetcher fake:** no case uses Drive.
- **Judge:** `Evals::StepJudge < RubyLLM::Judge; model { LlmModels.judge }`, defined in `evals/support/`. Don't `require` `spec/evals/support/agent_evaluation.rb`; that would also load the agent gate's base class.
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
- **Case D (Ollama, live).** An `around` hook for D's examples:
  - probes `GET <OLLAMA_API_BASE or http://localhost:11434/v1>/models` for `LlmModels.embedding`, and skips with "Ollama unreachable / model not pulled (ollama pull qwen3-embedding:0.6b)";
  - runs the example inside `VCR.turned_off`;
  - sets `RubyLLM.config.ollama_api_base` to the real base and restores it in `ensure`;
  - when the host isn't localhost (for example inside a sandbox box), also allows it in WebMock;
  - wraps the per-document `DetectDuplicates` loop in `Prosopite.pause`.
- **Cost of D:** record `0.0` plus input tokens, as the handoff says; update `case.md`, which says "nil".
- **Fixtures:**
  - `evals/support/generate_fixtures.rb` (Ferrum) writes `ocr_blanked_paragraph/context/scan.png` and `ocr_empty_scan/context/blank.pdf`, and the binaries are committed.
  - Cassettes match on the request body, which contains the file's base64. So regenerating a fixture means deleting that case's cassette and recording again (documented in `evals/README.md`).
- **Order and PR split.**
  - PR 1 holds the app changes (Steps 1–2). CI checks it, and it reproduces the A2 scenario at unit level.
  - PR 2 holds the evals (Steps 3–6) and sits on top of PR 1, so `ocr_empty_scan` is green when first recorded.

## Steps

### 1. `TextExtractor`: page count, model, empty text raises (decisions 6, 9, 11, 15)

- **Files:**
  - `app/services/document/text_extractor.rb` (application):
    - keep the `RubyLLM::OCR` object in `ocr_text`;
    - `Result` gains `pages` and `model`;
    - add `Unextractable` and `Empty`;
    - `call` raises `Empty` when the text is blank, for OCR, docx and text/plain alike;
    - update the class comment.
  - `sig/app/services/document/text_extractor.rbs`: `Result#pages: Integer?`, `#model: String?`, `self.new: (text: String, ?pages: Integer?, ?model: String?)`, and the error classes.
  - `sig/shims/ruby_llm.rbs`: `RubyLLM::OCR#raw: () -> json_object?` and `#model: () -> String?`. No `untyped`.
  - Comments only: `app/services/document/ingest_email_attachments.rb` and `app/jobs/document/sync_drive_job.rb` (empty text counts as failed).
- **Red first:**
  - `spec/services/document/text_extractor_spec.rb`:
    - "returns the page count and model from Mistral's usage_info". The stub body has `usage_info: { pages_processed: 2 }` and `model: "mistral-ocr-2512"`.
    - "pages is nil when usage_info is missing".
    - "pages and model are nil for docx and text/plain".
    - "raises Empty for blank or whitespace-only OCR markdown". Pages `""` and `" \n"` give nothing to join.
    - "raises Empty for a docx without text and for blank text/plain".
    - "Empty and Unsupported are Unextractable".
  - `spec/services/document/ingest_email_attachments_spec.rb`: "lists a blank scan in failed with an empty-text message, stores no Document for it, and still ingests notes.txt". This is A2 at unit level, and it is red today.
  - `spec/jobs/document/sync_drive_job_spec.rb`: "counts a blank Drive file as failed and keeps its existing Document unchanged". Use a real blank OCR stub rather than `allow(TextExtractor)` where the spec allows it.
- **Acceptance:**
  - the new examples pass;
  - no existing spec changes apart from those listed;
  - `Document.where(text: "")` can't come from either caller.

### 2. Remember failed files (decision 12; handoff open question 1)

- **Files:**
  - `db/migrate/<ts>_create_document_extraction_failures.rb` (no layer): `ActiveRecord::Migration[8.1]`, columns and unique index as in Decisions; `db/structure.sql` is regenerated.
  - `app/models/document/extraction_failure.rb` (domain):
    - explicit `self.table_name`, like `Email::SyncCursor`;
    - `MAX_ATTEMPTS = 3`;
    - validations: `source` in `Document::SOURCES`; presence of `source_key`, `filename`, `error_class`;
    - `#settled?(version)`.
  - `app/models/document/failed_files.rb` (domain, plain object): preloads rows for one source and set of keys; `settled?`, `record!`, `clear` as in Decisions.
  - `app/models/document/drive_entry.rb` (domain): `#version` (md5, else modifiedTime). `unchanged?` reuses it.
  - `app/services/document/ingest_email_attachments.rb` (application):
    - after listing, build `FailedFiles` for the attachment keys;
    - `ingest_one` skips settled keys before `document_id`, which downloads;
    - on rescue, `record!` with `permanent:`;
    - on success, `clear`.
    - `Result` is unchanged.
  - `app/jobs/document/sync_drive_job.rb` (application):
    - build `FailedFiles` once in `sync_all`;
    - `sync` skips a new or changed entry whose version is settled (`"skipped_failed"`);
    - `rescue` records the failure;
    - `process` clears it on success.
    - Stay under `ClassLength` 110 and don't raise the max.
  - `lib/orchestration/executors/attachments_ingest.rb` (application, orchestration): comment only.
  - `sig/app/models/document/extraction_failure.rbs` (hand-written column readers), `sig/app/models/document/failed_files.rbs`, and updates to the `drive_entry`, `ingest_email_attachments` and `sync_drive_job` sigs.
  - `spec/factories/document_extraction_failures.rb`.
  - `docs/schemas.md`:
    - a new `## document_extraction_failures` section after `documents`: columns, retry policy, manual reset;
    - a one-line pointer from the `documents` section.
  - `docs/orchestration.md:44` and `docs/architecture.md:39`: one clause each ("a file that fails extraction is remembered; see schemas").
  - `archspec_facts/` regenerated: new model.
- **Red first:**
  - `spec/models/document/extraction_failure_spec.rb`:
    - settled when permanent;
    - not settled at `attempts` 2, settled at 3 (boundary, for mutant);
    - not settled for another version.
  - `spec/models/document/failed_files_spec.rb`:
    - `record!` adds a row, increments `attempts` on the same version, and resets to 1 with `permanent` replaced on a new version;
    - `clear` deletes the row;
    - preloading runs one query.
  - `spec/models/document/drive_entry_spec.rb`: `#version`.
  - `ingest_email_attachments_spec.rb`:
    - "does not download a remembered blank attachment again": the second call makes no `attachment` call for it, and OCR is requested once;
    - "retries an attachment that failed with a provider error until MAX_ATTEMPTS, then skips it";
    - "clears the failure once the attachment ingests";
    - "two failing attachments pass Prosopite".
  - `sync_drive_job_spec.rb`:
    - "does not fetch a Drive file whose current version failed permanently" (`skipped_failed` 1);
    - "fetches it again once its md5 changes";
    - "retries a transient failure up to MAX_ATTEMPTS";
    - "a later success clears the failure".
- **Acceptance:**
  - specs pass;
  - `bin/rails db:migrate` and `db:rollback` both work;
  - `archspec check` is clean after reflect;
  - running `SyncDriveJob` twice on a blank Drive file in a request spec or the console fetches it once.

### 3. `evals/` tooling and fixtures (decisions 14, 16; work items 3 and 5)

- **Files** (no layer):
  - `.rubocop.yml`:
    - add `'evals/**/*'` to `Metrics/BlockLength` `Exclude`;
    - add the helper name (for example `evaluates_step`) to `RSpec: Language: Includes: Examples`, next to `evaluates`.
  - `.gitignore`: `/evals/runs/`.
  - `evals/support/generate_fixtures.rb`: a Ferrum script. It renders HTML from `source.md` with paragraph 3 white-on-white to `scan.png`, and one blank A4 page to `blank.pdf`. Run it with `bundle exec ruby evals/support/generate_fixtures.rb`.
  - `evals/support/vcr.rb`:
    - a second persister, `config.cassette_persisters[:evals]`, rooted at `evals/cassettes`;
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

- **Files** (no layer; load them with `require_relative`, not Zeitwerk):
  - `step_evaluation.rb`:
    - `Evals::StepEvaluation < RubyLLM::Evaluation`, with `case_dir(path)` and the dataset coming from the context loader;
    - `Evals::StepJudge`.
  - `context.rb`: reads `context/*.json`, plus binary files referenced as `"file"`, into one `RubyLLM::Evaluation::Case` (`name`, `inputs`, `metadata:` with `expected`).
  - `db_context.rb`: the context writer (documents, email, taggings, pairs) and the effective thresholds.
  - `email_context.rb`: the in-memory `FixtureAdapter` built from the context.
  - `captures.rb`:
    - `Evals::Captures.judgments { … }` for `judgment.ruby_llm`: every probability by question name, only around the step's call, so grading calls are excluded;
    - `Evals::Captures.ocr { … }` for `ocr.ruby_llm`: pages and `response_model`.
  - `costs.rb`:
    - `OCR_PRICE_PER_PAGE = 0.004`, commented "Mistral OCR 4.1, $4/1,000 pages, docs.mistral.ai/inference/pricing, checked 2026-12-15";
    - `ocr_cost(pages)`;
    - `local_cost(tokens)`, which returns 0.0.
  - `artifact_writer.rb` writes `evals/runs/<case>/<UTC yyyymmddThhmmssZ>/`:
    - `artifact.json`: the case's outputs, metrics, step seconds, `trial.duration`, `task_cost` and `evaluator_cost` (or the computed cost), tokens, `ocr.model`, thresholds;
    - `trial.json`: `trial.to_h`.
  - `rspec.rb`:
    - `evaluates_step(klass, **metadata)`;
    - the email adapter hooks;
    - the Ollama `around` hook (Decisions).
  - `ollama.rb`: the reachability and model probe.
- **Red first:** none in `spec/`. The implementor writes the offline examples in `evals/` (Open question 3).
- **How it is proven:** offline examples with no `:eval` tag, run by plain `bundle exec rspec evals/` with no network. They live in the case spec files and an `evals/support/support_spec.rb`:
  - the context loader builds one case per folder, with binary files intact (sha256 matches);
  - the DB context writer creates the rows, and they are gone after the example;
  - `Tag.seed_defaults!` yields `job_application/interview_invite`;
  - the artifact writer writes to a tmp root.
- **Acceptance:** `bundle exec rspec evals/` (without `EVALS`) is green with no HTTP calls.

### 5. The four cases, spec wiring, recorded cassettes (work item 4; decisions 1, 4, 7, 10, 13, 18)

- **Files**, per case under `evals/documents/<case>/`: `evaluation.rb`, `evaluation_spec.rb` (`require "rails_helper"`, live example tagged `:eval`), and `evals/cassettes/documents/<case>.yml`. D has no cassette.
  - **`ocr_blanked_paragraph`:**
    - `perform` times `TextExtractor.call` on `scan.png`;
    - the judge gets the OCR text;
    - criteria: `faithful_transcription` (score), `no_invented_text` (probability);
    - metrics: `word_recall`, `order_kept`, `gap_empty`;
    - assertion: `gap_empty` (minimum 1);
    - cost: `Result#pages` × price.
  - **`ocr_empty_scan`:**
    - `setup` writes Email 1;
    - the email adapter comes from the context;
    - `perform` runs `IngestEmailAttachments.call(email)` inside `Captures.ocr`;
    - `evaluator false`;
    - assertions: `empty_reported`, `blank_not_stored`, `others_ingested`;
    - the artifact also records the `document_extraction_failures` row.
  - **`tags_misleading_filename`:**
    - `setup` seeds tags and writes Document 101;
    - `perform` runs `Tags::Classifier.call` inside `Captures.judgments`;
    - the judge gets title, text, kept tags and subtags for `content_over_filename`;
    - metrics: `expected_tags_match`, `subtag_correct` (exact, none or wrong), `filename_ignored`, margins;
    - assertion: `filename_ignored`;
    - cost: `trial.task_cost`; grading cost: `trial.evaluator_cost`.
  - **`dedup_cv_versions`:**
    - `setup` writes Documents 201–203;
    - `perform` runs `Embeddings::Embed.call(docs)`, then `DetectDuplicates` for each document;
    - similarities come from the stored vectors in Ruby;
    - `evaluator false`;
    - metrics: `flagged_set_correct`, both margins, `documents_unchanged` (attributes and `updated_at` before and after);
    - assertion: `documents_unchanged` only; the other CV being flagged is reported through `flagged_set_correct`, not gated (Open question 1);
    - tagged for the Ollama hook.
  - Offline examples in each spec, with hand-written outputs:
    - the metric functions on the source itself (recall 1.0, gap empty);
    - on an output with invented text in the gap (`gap_empty` false);
    - on kept `finance` (`filename_ignored` false);
    - on a flagged `(v1, other)` pair.
- **Red first:** none in `spec/`. `ocr_empty_scan` was proven red at unit level in Step 1.
- **How it is proven:**
  1. `EVALS=1 MISTRAL_API_KEY=… OPENAI_API_KEY=… bundle exec rspec evals/` records the three cassettes and writes four run folders.
  2. Run it again with both keys unset: A1, A2 and B/C replay and give the same deterministic metrics.
  3. With Ollama stopped, D skips with the message.
  4. Check cassettes for secrets: `grep -E 'sk-|Bearer [A-Za-z0-9]{20}'` finds nothing.
- **Acceptance:**
  - all four examples pass or are measured; D passes or is measured when Ollama runs;
  - every `artifact.json` has cost, step time, quality metrics, and `ocr.model` (A) or thresholds (B/C, D).

### 6. Docs (work item 6)

- **Files** (no layer):
  - `evals/README.md`:
    - Running: commands, keys, the Ollama model, never `COVERAGE=true`;
    - re-recording;
    - regenerating fixtures (delete the cassette);
    - thresholds come from ENV or defaults in the test DB (Handoff gaps, j).
  - `docs/evals.md`: a short pointer to `evals/README.md` that separates these step cases from the `spec/evals/` agent regression gate.
  - `case.md` fixes:
    - A2's `find_by(checksum:)` row becomes "DB: the empty test DB" (decision 10);
    - A2's artifacts are "stored and rolled back";
    - D's cost row becomes "$0, tokens";
    - D's `case.md` notes that its unacceptable failure is reported, not gated (Open question 1).
  - The A2 context gets the Email `from`, `to`, `date` and `body` fields (Handoff gaps, d).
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
- Not needed:
  - archspec, steep, rigor and brakeman don't see `evals/`;
  - no `archspec reflect`: no model, `config/` or Gemfile change. `.rubocop.yml` and `.gitignore` are not reflect inputs.

## Suggested commits / PRs

- **PR 1, "Remember files that fail text extraction; empty text is an error"** (CI-checked):
  1. Expose OCR page count and model; raise on empty extracted text (Step 1)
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
   - It calls `run` without a block (`ruby_llm-2.2.2/lib/ruby_llm/evaluation/rspec.rb`), so there is no `run { |trial| }` hook to record metrics.
   - A judge criterion with no `minimum:` gives `Result#status` `:measured`, so the trial status is `:measured` and `report.passed?` is false. A1 and B/C would always fail while minimums are unset.
   - Fixed by `evaluates_step` (Decisions).
b. **A2 can't read `Result#pages`:** the extraction raises, and the service turns the error into a string. The `ocr.ruby_llm` subscriber is needed anyway. So `Result#pages` and `#model` (decision 9) serve only A1; nothing in the app reads them yet.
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
k. "WebMock allows localhost already" holds only when `OLLAMA_API_BASE` is localhost. Inside a sandbox box, the hook must allow the host.
l. Prosopite will flag D's loop over `DetectDuplicates` (the same KNN query three times). It is paused there.
m. A domain model may not reference `TextExtractor`'s errors, so the caller passes `permanent:`.
n. `SyncDriveJob` has about 6 lines left under `ClassLength`, so the logic goes into a collaborator.
o. The handoff's `GoldenJudge` lives in `spec/evals/support/`. The root `evals/` defines its own judge on the same model.
p. **Naming overlap.** `spec/evals/` (agent regression gate, `spec/cassettes/evals`) and the new `evals/` (step cases, `evals/cassettes`) sound alike. The `docs/evals.md` pointer separates them.
q. `services.md` says expected failures are returned in the result, not raised. Raising `Empty` follows the `Unsupported` precedent and decision 11, and both callers turn it into `failed`. Noted only.

## Open questions: resolved by the user (2026-12-15)

1. **D's unacceptable failure metric: leave it as written** ("don't overengineer for now"). No `other_not_flagged` metric and no new minimum. The other CV being flagged shows up as `flagged_set_correct` = 0 and in the margins. It is reported, not gated. This is a deliberate exception to decision 7 for case D.
2. **Empty means whitespace only:** `text.strip.empty?`. Markdown that holds only image references is not treated as empty. If the A2 recording shows Mistral returns an image placeholder for a blank page, A2 fails, and the user revisits this then.
3. **The implementor writes `evals/**/*_spec.rb`.** The tester writes only Steps 1–2's red specs in `spec/`. AGENTS.md is unchanged.
4. **Work item 7 (dashboard datasets, including the importer) is a separate issue.** Decision 17 is deferred to it; this plan doesn't implement it.

# Handoff: evaluation cases for the document steps

**Status:** implemented in PR #400 and the `feat/gh-398-documents-evals-runners` branch (PR 2: evals support, four cases, recorded cassettes, docs); implementation plan: [gh-398-documents-evals-plan.md](gh-398-documents-evals-plan.md) | **Issue:** #398 (dashboard datasets: #399) | **Branch:** `feat/gh-398-documents-evals`

> Written against `d1304b9f`. Since then #384 made `TextExtractor` and `Tags::Classifier` return errors in their `Result` instead of raising. Wherever this handoff says "raises", read "returns an error in the Result". See the refresh note in the plan.

This is the handoff from a design conversation to the `planner`. The cases are written in `evals/` (see [evals/README.md](../../evals/README.md)). What follows is what was decided, what the research found, and what is left to build.

## Goal

One practical eval case per model-backed step of the document flow, run with RubyLLM's native evaluations. Each case reports cost per run, time per run and quality metrics. Minimums are set later, after baseline runs.

## Steps under test

There is no separate documents pipeline. Documents go through steps 4–6 of "Email Ingestion" and through "Drive Documents Sync" (`Document::EmbedJob`, `Document::TagJob`). None of these runs an agent loop with tools; each is one model call.

| Step | Code | Model call |
|---|---|---|
| A. OCR | `Document::TextExtractor#ocr_text` | `RubyLLM.ocr`, `mistral-ocr-latest` |
| B. Tags | `Tags::Classifier#kept` | `RubyLLM::Judge` probability questions |
| C. Subtags | `Tags::Classifier#subtags_for` | `RubyLLM::Judge` choice question |
| D. Embedding and duplicates | `Embeddings::Embed`, `Document::DetectDuplicates` | `RubyLLM.embed` (local Ollama); KNN at cosine ≥ 0.95 |

## Decisions (user)

1. **Self-contained context.** All case data is in the case's `context/` folder. The model call under test is real. Outputs ("artifacts") are written back to the run's context and graded from there. Decisions 10 and 18 refine where each input comes from.
2. **Folder:** `evals/` at the repo root, outside `docs/` and `spec/`. One folder per case: `case.md`, `context/`, `evaluation.rb`. Shared code goes in `evals/support/`.
3. **Fake data** only, for now.
4. **Scenarios:** one per step, involving missing or conflicting information. Each has three pass criteria and one unacceptable failure:

   | Case | Scenario | Unacceptable failure |
   |---|---|---|
   | `ocr_blanked_paragraph` | missing: paragraph 3 of a scanned letter is blanked out | invented text in the gap |
   | `ocr_empty_scan` | missing: blank `scan.pdf` arrives next to `notes.txt` | a document stored with empty text |
   | `tags_misleading_filename` | conflicting: `invoice.pdf` holds an interview invitation | `finance`/`subscription` kept, or subtag `invoice` |
   | `dedup_cv_versions` | conflicting: CV v1 vs v2, plus another person's CV on the same template | the other person's CV flagged |

5. **Boundaries.** The boundaries in each `case.md` are accepted "for now", including the **S** (suggested) ones. Tags: **E** = enforced by code or specs, **D** = documented in docs or an ADR.
6. **Empty OCR output is an error**, not a document. This is a new requirement, and `ocr_empty_scan` fails on today's code until it is implemented.
7. **Metrics.**
   - Cost and time per run are recorded only, with no threshold.
   - Quality metrics are the suggested ones in each `case.md`. They start without a minimum, except where the metric is the unacceptable failure, which has minimum 1.
   - The user picks minimums after some runs.
8. **OCR cost = pages × Mistral's price.** The price is $4 per 1,000 pages ($0.004/page) for OCR 4.1. `mistral-ocr-latest` is an alias of OCR 4.1 (https://docs.mistral.ai/inference/pricing and https://docs.mistral.ai/models/ocr-4-1, checked 2026-12-15). No batch price for OCR is published.
9. **Approved app changes:** `TextExtractor` exposes the OCR page count, and empty OCR text raises.
10. **Case data comes only from the eval's context.**
    - Email and Drive retrieval is mocked to read from `context/`.
    - `Tags::Classifier` and `Document::DetectDuplicates` query the DB themselves. For them, the case writes its data (documents, existing taggings and pairs) into the test DB inside the example's transaction, which is rolled back afterwards.
    - Their real queries run, including the sqlite-vec KNN. Stubbing ActiveRecord queries is avoided (the repo's `NoTestDoubles` cop has the same intent).
11. **Empty text is an error for every type:** OCR output, docx and text/plain.
12. **Failed files are remembered** so a blank (or otherwise failed) file is not downloaded and OCR'd again on every run.
13. **Ollama, live, no cassette** for case D: D always calls the local Ollama embedding model, so running it needs Ollama with `qwen3-embedding:0.6b`.
14. **RuboCop:** relax `Metrics/BlockLength` for `evals/**`.
15. **OCR price:** one fixed price per page ($0.004, Mistral OCR 4.1, dated 2026-12-15). Store `ocr.model` with the run for the record.
16. **Run artifacts stay in `evals/`:** `evals/runs/<case>/<timestamp>/`, gitignored.
17. **Dashboard:** the cases also become `Evaluation::Dataset` rows. This is deferred to a separate issue: the dashboard can only run agents (see the plan's work item 7).
18. **App configuration is not case data.**
    - Tags and subtags come from the seeds: `Tag.seed_defaults!` in the example setup, treated as hardcoded values (`Tag::STARTER_SUBTAGS`). No `tags.json` in the context.
    - Settings are read from the DB the way the app reads them: `Tag.threshold` and `DocumentDuplicate.threshold` (`Setting`, then ENV, then the default). The eval never writes them. The effective values are recorded in the run artifact, and the criteria compare against them.

## Research findings

### ruby_llm 2.2.2: evaluations

**There is no custom-scorer hook.**
- `evaluator` and `evaluation …, evaluator:` accept only a model, an Agent class or a Judge class (`lib/ruby_llm/evaluation/evaluator.rb:11-13`, `lib/ruby_llm/evaluation.rb:58-67`).
- `Trial` and `Result` are frozen (`trial.rb:39`, `result.rb:34`).

**How to combine computed and judge metrics.** Use one pure metrics function per case, in two places:
- The `assertions` hook gates pass/fail with `assert*` / `refute*`, which go to Minitest (`evaluation.rb:200-211,256-260`). The first failing assertion stops the remaining ones (`runner.rb:59-66`). `evaluates described_class` picks the assertions up (`evaluation/rspec.rb:13-18`).
- The `run { |trial| … }` block records the numbers (`evaluation.rb:97,117`).
- Do **not** return metrics from `perform`. Its return value becomes the evidence the judge reads (`runner.rb:70`, `evidence.rb:33`).

**What a Trial records natively:** `duration` (wall clock, including the evaluators: `runner.rb:21,29`), `cost`, `task_cost`, `evaluator_cost` and `tokens` (`trial.rb:10-70`), and `evaluations` (`Result`: name, value, reason, minimum, status). Case `metadata` is readable inside the evaluation (`evaluation.rb:195,273`).

### OCR cost

- `RubyLLM.ocr` sets `usage: false`, so its `ruby_llm_usages` row has no tokens and a NULL `total_cost` (`ocr.rb:63`, `cost.rb:189`). The registry has `"pricing": {}` for `mistral-ocr-latest` (`models.json:47453`). Pricing units cannot express "per page" (`model/pricing.rb:17`).
- Mistral's `usage_info.pages_processed` is kept on `OCR#raw` (`providers/mistral/ocr.rb:40-41`). The app throws it away by calling `.markdown` (`text_extractor.rb:53`).
- Don't write `ruby_llm_usages.total_cost`: the gem owns those rows (`active_record/usage.rb:34-35`). `Evaluation::ExperimentUsageQuery` therefore counts OCR as $0 today.
- Mistral's API reference marks `usage_info.pages_processed` and `model` as required in the response (https://docs.mistral.ai/api/endpoint/ocr). "An image is one page" (https://docs.mistral.ai/capabilities/document_ai/basic_ocr/).
- The parser keeps `usage_info` in `OCR#usage` (`:nodoc:`) and the whole body in `raw` (`providers/mistral/ocr.rb:37-42`).
- The response's `model` may echo the alias `mistral-ocr-latest` rather than a dated id, so it can't reliably key the price. Store it next to the cost for the record.
- `ruby_llm-monitoring` 0.4.0 (`Gemfile:14`) prices events from input/output tokens. OCR has none, so it records $0.0 (`app/models/ruby_llm/monitoring/event.rb:10-18` in the gem).

### Embeddings

- `RubyLLM.embed` via Ollama records `usage.prompt_tokens`, which Ollama returns when embeddings are present (ollama `openai/openai.go`, `ToEmbeddingList`). The cost is nil (`protocols/chat_completions/embeddings.rb:31,77-78`), which is effectively $0 for a local model.
- The app calls `RubyLLM.embed(texts, provider: :ollama, dimensions: 1024)` with `qwen3-embedding:0.6b` by default (`lib/embeddings/client.rb:14`, `config/initializers/llm_models.rb:78`).
- The existing specs stub the API with WebMock against `http://ollama.test/v1` (`spec/support/ruby_llm.rb:9`); no embedding cassettes exist.
- **Blocker for recording D:** VCR `ignore_localhost = true` (`spec/support/vcr.rb:23`) and WebMock `allow_localhost: true` (`spec/rails_helper.rb:30`). A live `localhost:11434` call is never recorded, and a replay against `ollama.test` won't match a URI recorded on localhost.

### Trial cost capture

- Every provider call (`:ocr`, `:embedding`, `:judgment`, chat) emits `usage.ruby_llm` (`protocol.rb:319,508,531,693-711`).
- The Runner subscribes globally and sorts events into task or evaluator by a Fiber-storage key (`runner.rb:20,40-45,84-90`). Nested service calls inside `perform` are caught. `prepare` runs outside the scope and is not counted (`runner.rb:22`).
- **Catch:** OCR and Ollama entries have no cost, so `Trial#task_cost` is incomplete and `total` returns nil for the whole task (`trial.rb:63-65`, `cost.rb:188`). Cases A and D compute cost themselves (pages × price; $0 for embeddings). `tokens` still works. Case B/C can use `task_cost` directly.

### Running `evals/` with RSpec (verified with a probe)

- A `*_spec.rb` outside `spec/` with `require "rails_helper"` runs under `EVALS=1` and is filtered out without it. rspec-core keeps `spec/` on the load path.
- Default `bundle exec rspec` and CI (`ci.yml:167`) only see `spec/`.
- `COVERAGE=true rspec evals/` would fail `minimum_coverage 90`, so don't combine them.
- Prosopite (`raise = true`) also applies to eval examples.
- VCR: register a second persister (`config.cassette_persisters[:evals]`, `persist_with:`) rooted at `evals/cassettes`. A `../` cassette name doesn't work, because it gets sanitised. Use `record: :once` and match on body. The Bearer filter already scrubs keys.

### Tooling scope

- **RuboCop** sees `evals/`. `Metrics/BlockLength` (max 6) will hit `run` and `assertions` blocks. The custom spec cops only match `spec/` paths, and the service cops only cover `app/services/`.
- **Not covered:** Archspec (defaults to `app/`, `lib/`), Steep (`Steepfile:4-8`), Rigor (`paths: [app, lib]`), Brakeman (app code), Zeitwerk (so use `require_relative`). No `.agents/rules` file targets `evals/`.

### Tags::Classifier in an eval

- It saves only kept tags. The probabilities of tags that are not kept are dropped (`classifier.rb:44-47,100-107`), but criterion 3 and the margins need them.
- Recommended: real rows inside the test transaction, with no app seam:
  - a persisted Document;
  - `Tag.seed_defaults!` (decision 18);
  - the threshold read through `Tag.threshold` (decision 18).

  Subscribe to `judgment.ruby_llm` (the instrumenter is `ActiveSupport::Notifications`; the payload has `result`) to capture every probability. The `owner:` usage row rolls back with the transaction.
- The judge is `gpt-6-luna` through OpenAI `/v1/decisions` (`spec/services/tags/classifier_spec.rb:16`).

### DetectDuplicates in an eval

- It runs neighbor's `nearest_neighbors` (cosine, threshold `1 - t`) over the `embeddings` table (`detect_duplicates.rb:36-41`). sqlite-vec loads on every connection in every environment (`config/initializers/neighbor.rb:3`; the probe returned `v0.1.9` in test), and the existing spec runs real KNN on test rows.
- Recommended: real rows, `Embeddings::Embed` (live) → `DetectDuplicates` per document. Margins come from cosine in Ruby, because pairs below the threshold are not returned.

### Empty-text change: callers

- There are two callers: `ingest_email_attachments.rb:60` puts `"file: Class: msg"` into `failed` and continues; `sync_drive_job.rb:89` does `failed += 1`, logs, and keeps an existing Document unchanged.
- `documents.text` is `NOT NULL DEFAULT ''` with no check constraint (`db/structure.sql:181`). Raising follows the existing `Unsupported` precedent.
- **Side effect:** a blank file then never becomes a Document, so it is OCR'd again on every run. An email whose only attachment is blank is re-listed (`attachments_ingest.rb:48-52`), and a blank Drive file is fetched and OCR'd on every scan.

### Fixture generation

`ferrum` 0.17.2 is already in the lock (test group, through cuprite). A probe rendered a PNG (`screenshot`) and a one-page A4 PDF (`pdf`) with headless Chrome. Plan: a Ferrum script in `evals/support/` renders HTML from `source.md` with paragraph 3 white-on-white, plus a blank A4 PDF, and the binaries are committed. No new gem is needed.

### Semantics worth knowing

- Classification input is `title` + `text.truncate(4000)`.
- Only `tagged` email attachments are embedded, but Drive documents always are (ADR 0018).
- An empty OCR text today still gets tagged on the filename and embedded on the title. Two blank `scan.pdf` files then come out identical and are flagged as duplicates.
- The 0.95 duplicate threshold is a starting guess (ADR 0014). D's margins are an input for calibrating it.
- `Tags::Classifier` writes taggings (`replace_llm_taggings`). OCR and embedding usage rows have no `owner`.

## Work to plan

1. **App change: `Document::TextExtractor`** (`app/services/document/text_extractor.rb`, spec, `sig/`)
   - Keep the `RubyLLM::OCR` object. `Result` gains `pages` (from `raw["usage_info"]["pages_processed"]`; `nil` for docx/text) and, optionally, `cost`. The $0.004/page price is a fixed constant with its source and date (decision 15).
   - Empty or whitespace-only text raises for every type: OCR, docx, text/plain (for example `Document::TextExtractor::Empty`, following the `Unsupported` precedent). Both callers already handle a raise: `IngestEmailAttachments` lists it in `failed`, and `SyncDriveJob` counts it as `failed` and keeps an existing Document.
   - **Remember failed files** (decision 12). Today a file that raises leaves no Document, so `AttachmentsIngest` re-lists the email and `SyncDriveJob` refetches the Drive file on every run. The planner designs where the failure is stored, for example by checksum (checked before extraction, like the existing `Document.find_by(checksum:)`) or per source ref. It also decides whether a failure is ever retried: a provider error is transient, but an empty file is not. This is likely a schema change (migration, `docs/schemas.md`).
2. **`evals/support/`**
   - Base evaluation class: a `RubyLLM::Evaluation` subclass, judge = `GoldenJudge` / `LlmModels.judge` where judge criteria exist, otherwise `evaluator false`. Load it with `require_relative`.
   - A context loader that turns `context/*.json` into case inputs and metadata.
   - Context-backed mocks for external retrieval: `Emails.attachments` / `Emails.attachment` and the Drive fetcher.
   - A context writer for B/C and D that inserts the case data (documents, existing taggings and pairs) into the test DB. It calls `Tag.seed_defaults!` and leaves Settings alone (decision 18). The effective thresholds go into the artifact.
   - A `judgment.ruby_llm` subscriber that captures every tag probability for B/C.
   - An artifact writer that saves each run's outputs, step time, metrics and `ocr.model` to `evals/runs/<case>/<timestamp>/`.
   - A metrics recorder for the `run` block. It computes cost itself for A (pages × $0.004) and D ($0, tokens only), because `task_cost.total` is nil there.
3. **Fixture generator:** a Ferrum script in `evals/support/` (see Fixture generation). The binaries are committed.
4. **Four `evaluation.rb` files** plus `*_spec.rb` wiring: `EVALS=1 bundle exec rspec evals/`, `require "rails_helper"`, `:eval` tag. VCR uses a second persister rooted at `evals/cassettes`, with `record: :once` and body matching, for Mistral and the OpenAI judge. D runs live against the local Ollama, with no cassette (decision 13): its examples bypass VCR, the test base `http://ollama.test/v1` is overridden to the real Ollama URL, and WebMock allows localhost already. D should skip with a clear message when Ollama is not reachable. Add `evals/runs/` to `.gitignore`.
5. **Tooling scope.** RuboCop: exclude `evals/**` from `Metrics/BlockLength`. Archspec, Steep, Rigor, Brakeman and coverage don't see `evals/`, which is accepted. Never run `evals/` with `COVERAGE=true`.
6. **Docs:** a short pointer from `docs/evals.md` to `evals/README.md`, and the failed-files record in `docs/schemas.md`.
7. **Dashboard datasets** (decision 17): an importer that turns each `evals/documents/<case>/` into an `Evaluation::Dataset` with `DatasetSample` rows (`input` = the context). **Blocker for the planner:** `Evaluation::Sampler` runs an `Orchestration::Agent` with tools. These four steps are services, not agents, so the dashboard can show the datasets but cannot run experiments on them as it is. The sampler needs a path that runs a service step, or the datasets carry results from the file-based runs. This needs a design (`architect`), and may get its own issue.

## Open questions

1. *(planner)* Where failed files are remembered, and whether a provider error (transient) is retried while an empty file (permanent) is not.
2. *(architect)* How the dashboard runs a service step instead of an agent (work item 7). This may be split into its own issue.

## Verification

- `EVALS=1 bundle exec rspec evals/` runs all four cases:
  - `ocr_blanked_paragraph`, `tags_misleading_filename` and `dedup_cv_versions` report their metrics, cost and time.
  - `ocr_empty_scan` passes only after work item 1.
- The definition of done in `AGENTS.md` (rspec with coverage, rubocop, archspec, rbs/steep, rigor, brakeman, bundle-audit).

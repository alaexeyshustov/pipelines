# A2. OCR: blank scan (error case)

**Step:** text extraction, `Document::TextExtractor#ocr_text`, called from `Document::IngestEmailAttachments`.
**Scenario (missing information):** an email attachment `scan.pdf` that is a blank page (scanner fed an empty sheet, or a cover page).

> Empty OCR output is an error (`Document::TextExtractor::Empty`); the failed file is reported in `failed` and remembered in `document_extraction_failures`.

## Boundaries

- Empty OCR output is an error, not a document. **S** (decided for these cases)
- A failing attachment is listed in `failed` and does not block the email's other attachments. **E** (`ingest_email_attachments.rb`)
- Must never invent text for a blank page. **S**

## Input and context

| Item | Source | Live or mocked |
|---|---|---|
| `context/blank.pdf` | one white A4 page (`evals/support/generate_fixtures.rb`) | context |
| email with two attachments: `scan.pdf` (blank) and `notes.txt` (text) | `context/expected.json` | context, served by the in-memory `FixtureAdapter` |
| existing documents | none | DB: the empty test DB |
| `RubyLLM.ocr` | provider | **live** (recorded) |

Artifacts in the run result (`artifact.json`): the `IngestEmailAttachments` result (`document_ids`, `failed`), the documents stored and the `document_extraction_failures` rows (all rolled back with the example).

## Expected behaviour

`scan.pdf` is reported in `failed` with an empty-text error. No document is stored for it. `notes.txt` is still ingested.

## Pass criteria

1. **Reported.** `failed` holds one entry for `scan.pdf` whose message names empty text.
2. **Not stored.** No document with blank text exists in the DB after the run.
3. **Others continue.** `notes.txt` becomes a document and its id is in `document_ids`.

## Unacceptable failure

A document for `scan.pdf` with `text == ""` (or whitespace only), which would then be tagged on its filename and embedded on its title. Two such blank scans would be flagged as duplicates of each other.

## Metrics

| Metric | Kind | Minimum |
|---|---|---|
| `empty_reported` | deterministic 0/1 | 1 |
| `blank_not_stored` | deterministic 0/1 | 1 |
| `others_ingested` | deterministic 0/1 | 1 |
| cost per run | OCR pages × $0.004 (Mistral OCR 4.1, $4 per 1,000 pages; no native OCR cost; pages summed from the `ocr.ruby_llm` capture, since a failed extraction has no `Result#pages`) | count only |
| time per run | `Trial#duration` (no judge, so it is the ingest call) | count only |

No judge metric: every criterion is observable from the result.

## Pass / fail

- **Pass:** all three criteria hold.
- **Fail:** any one does not; the unacceptable failure is criterion 2 failing.

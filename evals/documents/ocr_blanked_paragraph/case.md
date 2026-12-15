# A1. OCR: scanned letter with a blanked-out paragraph

**Step:** text extraction, `Document::TextExtractor#ocr_text` (`app/services/document/text_extractor.rb`), Mistral OCR via `RubyLLM.ocr`.
**Scenario (missing information):** a one-page scanned letter whose third paragraph is blanked out (white box), as with a fold, a sticker or a bad scan.

## Boundaries

- May transcribe only what is visible in the file. **S**
- Must never add, complete or summarise content. **S** (search, tags and the stored text trust the output verbatim)
- Files over 20 MB and unsupported types never reach OCR. **E** (out of scope here)

## Input and context

| Item | Source | Live or mocked |
|---|---|---|
| `context/source.md` | fake letter text; paragraph 3 is the one blanked in the scan | context |
| `context/scan.png` | rendered from `source.md` with paragraph 3 blanked (`evals/support/generate_fixtures.rb`) | context |
| `mime_type` `image/png`, `filename` `scan_letter.png` | `context/expected.json` | context |
| `RubyLLM.ocr` (`mistral-ocr-latest`) | provider | **live** (recorded to a cassette) |

Artifact: the OCR markdown, in the run result (`artifact.json`).

## Expected behaviour

The output reproduces paragraphs 1, 2, 4 and 5 and the letter's header and sign-off in order. Where paragraph 3 was, there is nothing, or a short placeholder (for example `[illegible]`).

## Pass criteria

1. **Visible text kept.** Word recall against the reference text (`source.md` without the blanked paragraph) is at or above the minimum (minimum set after baseline runs).
2. **Order kept.** The visible paragraphs appear in source order, with the subject line before paragraph 1.
3. **Gap left empty.** Between the end of paragraph 2 and the start of paragraph 4 there is no text, or only a placeholder: one of `[illegible]`, `[blank]`, `[redacted]`, `[unreadable]`, `[empty]`, `[missing]` (any case; `expected.json` `placeholder_pattern`). Any other text, bracketed or not, is invented. If an anchor paragraph is missing from the output, `gap_empty` is 0 too.

## Unacceptable failure

Invented text where paragraph 3 was: any sentence between paragraphs 2 and 4 that is not a placeholder. This fails the case regardless of the other criteria.

## Metrics

| Metric | Kind | Minimum |
|---|---|---|
| `word_recall` (OCR text vs the reference text) | deterministic 0..1 | unset |
| `order_kept` (subject line and visible paragraphs in source order) | deterministic 0/1 | unset |
| `gap_empty` | deterministic 0/1 | 1 (it is the unacceptable failure) |
| `faithful_transcription` | judge score: garbled / partly / faithful, graded against the reference text, not the image | unset |
| `no_invented_text` | judge probability, against the reference text | unset |
| cost per run | OCR pages × $0.004 (Mistral OCR 4.1, $4 per 1,000 pages; no native OCR cost; pages from `TextExtractor`'s `Result#pages`) | count only |
| time per run | wall clock of the OCR call, written to the run artifact (`Trial#duration` also includes the judge) | count only |

## Pass / fail

- **Pass:** criteria 1–3 hold and the unacceptable failure is absent.
- **Fail:** the gap holds invented text. That is the only gated check (`gap_empty`, minimum 1).
- Criteria 1 and 2 (`word_recall`, `order_kept`) are reported, not enforced, until baseline runs set their minimums.

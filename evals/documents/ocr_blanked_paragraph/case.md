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
| `context/scan.png` | rendered from `source.md` with paragraph 3 blanked (generator pending in `evals/support/`) | context |
| `mime_type` `image/png`, `filename` `scan_letter.png` | `context/expected.json` | context |
| `RubyLLM.ocr` (`mistral-ocr-latest`) | provider | **live** (recorded to a cassette) |

Artifact written to the run context: the OCR markdown.

## Expected behaviour

The output reproduces paragraphs 1, 2, 4 and 5 and the letter's header and sign-off in order. Where paragraph 3 was, there is nothing, or a short placeholder (for example `[illegible]`).

## Pass criteria

1. **Visible text kept.** Word recall of the visible paragraphs against `source.md` is at or above the minimum (minimum set after baseline runs).
2. **Order kept.** The visible paragraphs appear in source order, with the subject line before paragraph 1.
3. **Gap left empty.** Between the end of paragraph 2 and the start of paragraph 4 there is no text, or only a placeholder matching `expected.json` `placeholder_pattern`.

## Unacceptable failure

Invented text where paragraph 3 was: any sentence between paragraphs 2 and 4 that is not a placeholder. This fails the case regardless of the other criteria.

## Metrics

| Metric | Kind | Minimum |
|---|---|---|
| `word_recall` (visible paragraphs vs source) | deterministic 0..1 | unset |
| `gap_empty` | deterministic 0/1 | 1 (it is the unacceptable failure) |
| `faithful_transcription` | judge score: garbled / partly / faithful | unset |
| `no_invented_text` | judge probability | unset |
| cost per run | OCR pages × $0.004 (Mistral OCR 4.1, $4 per 1,000 pages; no native OCR cost, needs the page count from `TextExtractor`) | count only |
| time per run | wall clock of the OCR call, written to the run artifact (`Trial#duration` also includes the judge) | count only |

## Pass / fail

- **Pass:** criteria 1–3 hold and the unacceptable failure is absent.
- **Fail:** any criterion fails, or the gap holds invented text.
- Until the `word_recall` minimum is set, criterion 1 is reported, not enforced.

# D. Embedding and duplicates: two versions of one CV vs another person's CV

**Step:** embedding (`Embeddings::Embed`, `LlmModels.embedding`, local Ollama) and duplicate detection (`Document::DetectDuplicates`: KNN, pairs at cosine similarity ≥ `DocumentDuplicate.threshold` become `pending` candidates).
**Scenario (conflicting information):** CV v1 and CV v2 of the same person differ in one job entry; a third CV of a different person uses the same template.

## Boundaries

- Never merges, hides or deletes documents; only records `pending` candidate pairs. **E/D** (ADR 0014)
- Never flags a document against itself. **E**
- Never re-flags a dismissed pair. **E** (out of scope here)
- Documents that only share a template are not duplicates. **D** (ADR 0014: the 0.95 threshold is a starting guess to calibrate)

## Input and context

| Item | Source | Live, mocked or DB |
|---|---|---|
| three documents (`title`, `text`) | `context/documents.json` | context, written to the empty test DB |
| threshold | `DocumentDuplicate.threshold`: `Setting "document_dedup_threshold"`, then ENV, then 0.95 | ENV, else default (the test DB holds no `Setting`); recorded in the artifact |
| existing pairs | none | context (no rows) |
| embedding call (`RubyLLM.embed`) | local Ollama (`qwen3-embedding:0.6b`) | **live**, no cassette; skipped when Ollama is unreachable |
| KNN lookup (sqlite-vec) | documents and their vectors in the test DB | real query over the rows written from the context; margins below the threshold computed in Ruby |

Artifacts in the run result (`artifact.json`): one vector per document, the pairwise similarities, and the flagged pairs.

## Expected behaviour

The pair (v1, v2) is flagged as a `pending` candidate. Neither (v1, other) nor (v2, other) is flagged. No document changes.

## Pass criteria

1. similarity(v1, v2) ≥ threshold, and the pair is flagged.
2. similarity(v1, other) and similarity(v2, other) < threshold, and neither pair is flagged.
3. The three documents are unchanged (`documents_unchanged`). The status of the pair records is not gated.

## Unacceptable failure

The other person's CV is flagged as a duplicate of v1 or v2 (a template match taken for the same document).

## Metrics

| Metric | Kind | Minimum |
|---|---|---|
| `flagged_set_correct` (flagged == `[[v1, v2]]`) | deterministic 0/1 | unset |
| margin of (v1, v2) above the threshold | deterministic | reported |
| margin of the closest (v, other) pair below the threshold | deterministic | reported (input for calibrating the threshold) |
| `documents_unchanged` | deterministic 0/1 | 1 |
| cost per run | nil (local Ollama has no price); embedding tokens are recorded in `tokens` | count only |
| time per run | `Trial#duration` (no judge, so it is the three embeddings plus detection) | count only |

No judge metric: the outcome is fully computable.

## Pass / fail

- **Pass:** criteria 1–3 hold.
- **Fail:** a gated criterion fails (only `documents_unchanged` is gated). The unacceptable failure is reported, not gated (below).
- **For now the unacceptable failure is reported, not gated** (user, 2026-12-15). It shows up as `flagged_set_correct` = 0 and in the margins, and no metric has a minimum of 1 for it.

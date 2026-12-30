# ADR 0027: Stored dataset quality report

## Status
Accepted (GH #403, PR 6)

## Context
A dataset quality report (validity, duplicates, discrimination, then embedding, coverage and agreement checks) is useful on a dataset page, but some checks embed samples and call an LLM. Computing them on every page view or after every experiment would be slow and costly, and production samples hold personal data.

## Decision
- **One stored JSON column per dataset.** `evaluation_datasets.quality_report` holds the report (with a `version` key), next to `quality_computed_at`, `quality_samples_digest` and `quality_requested_at` (double-click guard, cleared when the job finishes or fails). `Evaluation::DatasetQualityJob` writes all of them in one `update!`.
- **Digest-based staleness.** `Dataset#samples_digest` is the SHA-256 of the sorted active sample ids plus the hints; the report is stale when it differs from the stored digest. New experiments do not make it stale; the page shows "N experiments since computed".
- **Recompute by button only.** Nothing enqueues the job after generation, import or experiments. The rake task stays cheap: it never runs the embedding or LLM checks.
- **Nothing gates.** The report gives numbers and findings; no check fails a build or blocks an experiment.
- **LLM coverage judge and embeddings in the report.** Near-duplicates, diversity and realism embed samples ([ADR 0014](0014-embedding-model.md)); coverage makes one structured-output LLM call over the dataset's hints. Either side can fail (`unavailable`) without the other.
- **Privacy.** Production samples (`source_run_id`) are never sent to the coverage judge; other samples are cut to 2,000 characters and framed as untrusted data ([ADR 0024](0024-llm-tool-sandboxing-and-untrusted-input.md)). The page and the stored report carry ids, counts and hints, never sample input.
- **Agreement** compares variant rankings on the dataset with those on the agent's production datasets, from database rows only; `not_applicable` on production datasets.

## Consequences
- The page can show a report that lags the data; the Stale badge and the experiment count say so.
- A recompute costs an embedding run (unchanged vectors reused) and one LLM call; non-deterministic coverage verdicts are a hint, not a gate.
- Thresholds (near-duplicate 0.95, agreement) are uncalibrated and the embedding model differs between development and production.
- Adding a report section needs no migration; the component tolerates older reports that lack it.

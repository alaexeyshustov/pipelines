# ADR 0022: Tracked dataset files

## Status
Accepted (GH #403, PR 3)

## Context
Synthetic evaluation datasets lived only in the database: they could not be reviewed, diffed or shared, and the wizard's Resync button re-seeded a dataset from production runs, mixing the two origins. Production inputs hold personal data and must not reach git.

## Decision
- **Synthetic datasets are files, production-seeded ones stay in the database.** `evaluation_datasets.source` is `db` or `file`; both run in experiments the same way. A file dataset has a unique `source_path` (`<agent slug>/<name slug>.jsonl`, validated against `Evaluation::Dataset::SOURCE_PATH_FORMAT`) under `evals/datasets`.
- **Format.** A header line, then one sample per line, compact JSON with keys sorted at every depth, lines sorted by `Evaluation::ContentKey`. The same key names a gate case and its file line. `Evaluation::DatasetFile` is pure and raises one error class, `DatasetFile::Error`, for every parse, import and export refusal.
- **Import never destroys.** A line that left the file retires its sample (`retired_at`); the same line coming back unretires the row; an edited line retires the old row and adds a new one. `content_key` is unique per dataset, retired rows included. Recorded results keep their sample.
- **Export is guarded and cannot overwrite.** A dataset with any `source_run_id` sample is refused, because seeded `expected_tool_calls` carry real tool results; so is any sample with non-empty `expected_tool_calls`, because the guard scans inputs only. The header optionally names the `generator` and a list of `hints` (non-blank strings, the kinds of input the dataset should cover; format version stays 1), which the exporter writes from `metadata` (hints only when non-empty) and the importer stores back, removing `hints` when the header has none. `Evaluation::DatasetExportGuard` refuses (never rewrites) text of 20+ characters shared with any production input of the agent and local database ids (`id`, `*_id`, `*_ids` keys in any case or camelCase, holding integers, digit strings or arrays of them). The exporter updates the database, writes a temp file next to the target and renames it last; a failure deletes the temp file and rolls back. A file left by a failed commit is accepted. The path is resolved under the real root and an existing file or a taken `source_path` is refused.
- **Experiments record their samples.** `evaluation_experiments.dataset_sample_ids` is set when the run starts. The experiment page, the completion threshold and crash recovery read it instead of the dataset's current samples, so retiring or adding samples never changes a finished or running experiment. The migration backfills older experiments with every sample their dataset had; the column defaults to `[]`, so there is no nil case.
- **Resync is removed** (route, action, wizard button and dialog, Stimulus controller). Production-based datasets come from `rake evaluation:seed_dataset`.

## Consequences
- A dataset's active samples are `DatasetSample.active`; the dataset list counts only those, and `DatasetCases` returns only those.
- The guard is a heuristic: it catches verbatim copies and ids, not paraphrases. A reviewer still reads the file in the pull request.
- A dataset exported once cannot be exported again; it is edited as a file and re-imported.
- No real dataset file is committed in this change; moving the gate's golden cases is later work.

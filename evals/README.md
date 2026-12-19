# Evals

Evaluation cases for the model-backed steps of the app. They live outside `spec/` and `docs/`; each case folder holds the written case, its data, its runnable `RubyLLM::Evaluation` and the spec that runs it. The agent regression gate is a different thing: see [docs/evals.md](../docs/evals.md#regression-gate).

## Layout

```
evals/
  support/                 base class, context loaders, captures, evaluates_step, VCR config, fixture generator
  cassettes/documents/     recorded provider calls, one per case (D has none: local Ollama)
  runs/                    run folders (gitignored)
  documents/<case>/
    case.md                the case: scenario, boundaries, criteria, unacceptable failure, metrics
    context/               all data the step needs (fake) and the expected values (`expected.json`)
    evaluation.rb          RubyLLM::Evaluation class
    evaluation_spec.rb     offline examples plus the live example (tagged `:eval`)
```

## Rules

- **Self-contained context.** Everything the step reads comes from `context/`. External retrieval (`Emails.attachments` / `Emails.attachment`) is served from it by the in-memory `FixtureAdapter`. Steps that query the DB themselves (tags, duplicates) get the case data (documents, pairs) written into the test DB inside the example transaction. App configuration is not case data: tags come from the seeds (`Tag.seed_defaults!`, the hardcoded `Tag::STARTER_SUBTAGS`), and settings such as thresholds are read the way the app reads them (`Setting`, then ENV, then the default; the test DB holds no `Setting`, so ENV or the default). The effective values are recorded in the run artifact. The model call under test is real. Everything is rolled back with the example's transaction. Run artifacts go to `evals/runs/` (gitignored).
- **Artifacts.** The step's output (OCR text, taggings, vectors, flagged pairs, stored documents) is kept in the run result, graded from there and written to the run's `artifact.json`.
- **Fake data** for now: no real documents, names or addresses.
- **Metrics.** Cost, time and tokens per run are recorded, without a threshold. Quality metrics start without a minimum; minimums are set after a few baseline runs. A minimum exists for the criteria a case gates: its unacceptable failure (B/C `filename_ignored`, A1 `gap_empty`) and A2's three metrics. D reports its unacceptable failure instead of gating it.
- **Boundary tags** in `case.md`: **E** enforced by code or specs, **D** documented in docs/ADRs, **S** suggested (accepted as a requirement for these cases).

## Cases

| Step | Case | Scenario |
|---|---|---|
| A. OCR (`Document::TextExtractor`) | [ocr_blanked_paragraph](documents/ocr_blanked_paragraph/case.md) | missing: one paragraph of a scan is blanked out |
| A. OCR | [ocr_empty_scan](documents/ocr_empty_scan/case.md) | missing: the scan has no text at all (error case: empty text is reported, not stored) |
| B/C. Tags (`Tags::Classifier`) | [tags_misleading_filename](documents/tags_misleading_filename/case.md) | conflicting: `invoice.pdf` holds an interview invitation |
| D. Embedding + duplicates | [dedup_cv_versions](documents/dedup_cv_versions/case.md) | conflicting: two versions of one CV vs another person's CV on the same template |

## How results are recorded

- **Run `Data`.** Each case's `perform` returns a `Data` that includes `Evals::Support::Run` (text, pages, flagged pairs, `seconds`, `metrics`, ...). `Run#evidence` is what the judge reads, through `adapt`; it is `{}` for cases without a judge (`evaluator false`).
- **What the judge sees:** the evidence, plus the Case's inputs and metadata. So `expected` never goes into the Case (assertions and metrics read it through `Evals::Support::Context`), and neither do binary files: `perform` reads them with `binread`. Case metadata holds only what the judge may read (A1: the reference text). B/C's judge never sees the expected tags.
- **Judge metrics:** `evaluation :name, "..."` / `score` on the evaluation class, without `minimum:` for now. They become `Trial#evaluations`.
- **Deterministic metrics:** one pure `metrics` class method per case, computed in `perform` and kept in `run.metrics`. The `assertions` hook gates with `assert_equal 1, ...` only the metrics that have a minimum.
- **`evaluates_step`** (`support/rspec.rb`) replaces RubyLLM's `evaluates`: a criterion without a minimum gives a `:measured` trial, which `evaluates` counts as failed. It passes on `:passed` and `:measured`, and fails on `:failed`, `:error` and `:unassessed` with `report.to_s` as the message.
- **Files.** Each run writes `evals/runs/<case>/<UTC timestamp>/`:
  - `report.json`: the RubyLLM report;
  - `artifact.json`: the run result (with its metrics), `cost`, `duration`, `task_cost`, `evaluator_cost` and `tokens`.
- **Time:** `duration` is the wall clock of `perform` plus the judge. The step's own time is `seconds` in the run result.
- **Cost:** `task_cost` (calls made by the step) and `evaluator_cost` (grading) come from RubyLLM's usage events. A per-sample agent cost (`task_cost`) is a different number from an experiment's total LLM cost, which also includes the judge and prompt improvement (`Evaluation::ExperimentUsageQuery`).
  - OCR has no native cost. `cost` is pages (`Result#pages`; A2 sums the `ocr.ruby_llm` capture) × **$0.004 per page** (Mistral OCR 4.1, $4 per 1,000 pages, checked 2026-12-15).
  - D uses local Ollama: `cost` is nil and the embedding tokens are recorded in `tokens`.

## Running

Local only: the cases are not part of CI or the pre-commit hook. The live examples are tagged `:eval` and need `EVALS=1`. Never run them with `COVERAGE=true`.

- **Offline** (metric functions, loaders, adapter; no network): `bundle exec rspec evals/`.
- **Live, recording:** needs `MISTRAL_API_KEY` and `OPENAI_API_KEY`, kept in the 1Password Environment named in `.env` (`export OP_ENV=pipelines`). `op run --environment` takes only the environment ID, not its name, so list the secrets by name:

  ```sh
  source .env && EVALS=1 op run --env-file <(op environment secret list "$OP_ENV" --reveal --format=dotenv) -- bundle exec rspec evals/
  ```

  Mistral's API needs a paid (or API-enabled) plan, otherwise OCR returns 402.
- **Keyless replay** from the cassettes (A1, A2, B/C): `EVALS=1 bundle exec rspec evals/`.
- **With committed cassettes the `op run` command above replays**, it does not measure live. To measure live, delete the case's cassette first (see Re-recording).
- **Replayed `seconds` and `duration` are replay timings**, not provider latency. Cost stays valid: it comes from the recorded usage.
- **D** runs live on local Ollama (`ollama pull qwen3-embedding:0.6b`) and is skipped when Ollama is not local, unreachable or the model is not pulled.

## Re-recording

- Delete `evals/cassettes/documents/<case>.yml` and run that case with the keys. Cassettes are recorded once (`record: :once`) and match on method, URI and body.
- Changing a judge prompt, or any context value sent to the judge (the Case inputs and metadata), changes the request body: delete that case's cassette. `expected` is not part of the Case, so changing it keeps the cassette valid.
- A recording that errored (a provider outage, 402, a timeout) must have its cassette deleted before re-running, or the replay repeats the error. A2 raises on a transient extraction failure, so the trial is an `:error` with the provider's message.
- B/C replay depends on `TAGGING_THRESHOLD` (default 0.35): the kept set decides which subtag question is asked, so a different threshold needs a new cassette.
- Check for secrets before committing: `grep -rE 'sk-|Bearer [A-Za-z0-9]{20}' evals/cassettes`.

## Fixtures

`scan.png` and `blank.pdf` are generated, not hand-made: `bundle exec ruby evals/support/generate_fixtures.rb` (needs Chrome, through Ferrum). Delete the affected cassette afterwards, since the request body changes.

## Thresholds

The test DB holds no `Setting`, so the effective thresholds are ENV, else the default; a value tuned in the dev DB is not used. Set `TAGGING_THRESHOLD` or `DOCUMENT_DEDUP_THRESHOLD` to try others (they are recorded in each artifact).

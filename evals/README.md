# Evals

Evaluation cases for the model-backed steps of the app. They live outside `spec/` and `docs/`; each case folder holds the written case, its data, and (later) its runnable `RubyLLM::Evaluation`.

## Layout

```
evals/
  support/                 shared base class, context-backed mocks, cost/time recording (pending)
  documents/<case>/
    case.md                the case: scenario, boundaries, criteria, unacceptable failure, metrics
    context/               all data the step needs (fake for now) and the expected values
    evaluation.rb          RubyLLM::Evaluation class (pending)
```

## Rules

- **Self-contained context.** Everything the step reads comes from `context/`. External retrieval (`Emails.attachments` / `Emails.attachment`, the Drive fetcher) is mocked to read from it. Steps that query the DB themselves (tags, duplicates) get the case data (documents, pairs) written into the test DB inside the example transaction. App configuration is not case data: tags come from the seeds (`Tag.seed_defaults!`, the hardcoded `Tag::STARTER_SUBTAGS`), and settings such as thresholds are read from the DB the way the app reads them (`Setting`, then ENV, then the default). The effective values are recorded in the run artifact. The model call under test is real. Run artifacts go to `evals/runs/` (gitignored).
- **Artifacts go back to the context.** The step's output (OCR text, taggings, vectors, flagged pairs) is written to the run's context and graded from there.
- **Fake data** for now: no real documents, names or addresses.
- **Metrics.** Cost and time per run are recorded, without a threshold. Quality metrics are suggested and start without a minimum; minimums are set after a few baseline runs.
- **Boundary tags** in `case.md`: **E** enforced by code or specs, **D** documented in docs/ADRs, **S** suggested (accepted as a requirement for these cases).

## Cases

| Step | Case | Scenario |
|---|---|---|
| A. OCR (`Document::TextExtractor`) | [ocr_blanked_paragraph](documents/ocr_blanked_paragraph/case.md) | missing: one paragraph of a scan is blanked out |
| A. OCR | [ocr_empty_scan](documents/ocr_empty_scan/case.md) | missing: the scan has no text at all (error case; fails on today's code) |
| B/C. Tags (`Tags::Classifier`) | [tags_misleading_filename](documents/tags_misleading_filename/case.md) | conflicting: `invoice.pdf` holds an interview invitation |
| D. Embedding + duplicates | [dedup_cv_versions](documents/dedup_cv_versions/case.md) | conflicting: two versions of one CV vs another person's CV on the same template |

## How results are recorded (ruby_llm 2.2.2)

- **Judge metrics:** `evaluation :name, "...", minimum:` on the evaluation class. They become `Trial#evaluations`.
- **Deterministic metrics:** one pure metrics function per case, used twice. The `assertions` hook gates pass/fail with `assert*`/`refute*` (only metrics that have a minimum). The `run` block records the numbers. They are not returned from `perform`, because that output is the evidence the judge reads. RubyLLM has no custom-scorer hook, and `Trial`/`Result` are frozen.
- **Time:** `Trial#duration` is the wall clock of `perform` plus the judge. The step's own time is measured inside `perform` and written to the run artifact.
- **Cost:** `Trial#task_cost` (calls made by the step) and `Trial#evaluator_cost` (grading) come from RubyLLM's usage events. A per-sample agent cost (`task_cost`) is a different number from an experiment's total LLM cost, which also includes the judge and prompt improvement (`Evaluation::ExperimentUsageQuery`).
  - Exception: OCR has no native cost (`usage: false`, empty registry pricing). It is counted as pages (`OCR#raw["usage_info"]["pages_processed"]`) × Mistral's price: **$4 per 1,000 pages ($0.004/page) for OCR 4.1**, which `mistral-ocr-latest` aliases (docs.mistral.ai/inference/pricing, checked 2026-12-15). This needs `Document::TextExtractor` to expose the page count.
  - Embeddings via local Ollama record tokens with no price.

## Running

Pending: `EVALS=1 bundle exec rspec evals/` once the evaluation classes exist.

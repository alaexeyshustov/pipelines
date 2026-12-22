# Evals

Local-only evaluation cases for model-backed document steps (`evals/documents/<case>/`: `case.md`, `context/`, `evaluation.rb`, `evaluation_spec.rb`; cassettes in `evals/cassettes/documents/`, gitignored runs in `evals/runs/`). Agent regression gate lives in [docs/evals.md](../docs/evals.md#regression-gate).

## Cases
| Step | Case | Scenario |
|---|---|---|
| OCR (`Document::TextExtractor`) | [ocr_blanked_paragraph](documents/ocr_blanked_paragraph/case.md) | One blanked paragraph in scan |
| OCR | [ocr_empty_scan](documents/ocr_empty_scan/case.md) | Empty scan (error reported, not stored) |
| Tags (`Tags::Classifier`) | [tags_misleading_filename](documents/tags_misleading_filename/case.md) | `invoice.pdf` containing interview invite |
| Embedding + dedup | [dedup_cv_versions](documents/dedup_cv_versions/case.md) | Same CV v1/v2 vs another person's CV (Ollama) |

## Design & Constraints
- **Self-contained fake context:** External reads use in-memory `FixtureAdapter`; DB-backed steps write inside the example transaction (rolled back). Tags come from `Tag.seed_defaults!`; thresholds resolve ENV -> default (test DB has no `Setting`, recorded in `artifact.json`). Boundary tags in `case.md`: **E** enforced, **D** documented, **S** suggested.
- **`Data` run + `adapt` + `assertions`:** RubyLLM 2.2 `RubyLLM::Evaluation` has no custom-scorer hook and `Trial`/`Result` are frozen. `perform` returns a `Data` including `Evals::Support::Run`; `Run#evidence` exposes only what the judge may see (hiding `expected`, computed `metrics`, and binary files). `assertions` gates only metrics with minimums.
- **`evaluates_step` (`support/rspec.rb`):** Accepts `:passed` and `:measured` (criteria without minimums, which RubyLLM's `evaluates` fails); fails on `:failed`, `:error`, `:unassessed`. `ocr_blanked_paragraph` and `tags_misleading_filename` raise `result.error` in `perform` so provider outages fail as `:error`.
- **Artifacts & cost:** Each run writes `report.json` and `artifact.json` (`cost`, `duration`, `task_cost`, `evaluator_cost`, `tokens`). `Trial#task_cost` is nil for OCR/Ollama (RubyLLM omits price when any call lacks one; `ruby_llm-monitoring` & `ExperimentUsageQuery` show `$0`). OCR cost ($0.004/page, Mistral OCR 4.1) lives in `evals/support/` because `RubyLLM.ocr` has `usage: false` and no per-page price config.
- **Tooling scope:** Excluded from ArchSpec, Steep, Rigor, Brakeman, Zeitwerk (`require_relative`), and CI/pre-commit; RuboCop scans it (`Metrics/BlockLength` excluded).

## Running & Re-recording
Never run with `COVERAGE=true`.
- **Offline:** `bundle exec rspec evals/`
- **Keyless replay (A1, A2, B/C) + live D (Ollama `qwen3-embedding:0.6b`):** `EVALS=1 bundle exec rspec evals/`
- **Record live (delete target cassette first):**
  ```sh
  source .env && EVALS=1 op run --env-file <(op environment secret list "$OP_ENV" --reveal --format=dotenv) -- bundle exec rspec evals/
  ```
- Cassettes use `record: :once` matching method/URI/body. Delete & re-record after changing judge prompt, Case inputs/metadata, `TAGGING_THRESHOLD`, or after an errored run (`expected.json` changes keep cassettes valid). Check secrets before commit: `grep -rE 'sk-|Bearer [A-Za-z0-9]{20}' evals/cassettes`.
- **Fixtures:** `bundle exec ruby evals/support/generate_fixtures.rb` (Ferrum/Chrome; `scan.png` kept ~1000 px wide because base64 sits in cassettes). Delete affected cassettes after regenerating.

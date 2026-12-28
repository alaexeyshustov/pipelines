# Architecture

Rails 8.1 / Ruby 4.0 personal email, document, and multi-agent pipeline app backed by SQLite (FTS5 + `sqlite-vec` via `neighbor`), RubyLLM, ViewComponent + Tailwind + Turbo + Stimulus, Falcon, Solid Queue.

## Conventions & Tooling
- **Services/Forms/Repos/RBS:** see `.agents/rules/`. Services are stateless `self.call` -> `new(...).call` returning `Result = Data.define(...)` (+ `ServiceResult` for expected failures, no `raise`; [ADR 0020](adr/0020-persistence-layer-and-service-results.md)).
- **State machines:** Rails `enum` for simple states; AASM only on `Evaluation::Experiment`.
- **CSP:** enforced everywhere, per-request script nonce, no inline `<script>`/`on*=` ([ADR 0016](adr/0016-content-security-policy.md)).
- **Auth:** default-deny `Authentication` concern on `ApplicationController`, `/jobs`, and `/monitoring`; single user via `bin/rails users:upsert` ([ADR 0017](adr/0017-authentication-default-deny.md)).
- **Mutation testing:** nightly full-suite gate against `docs/mutant_baseline.json` (`.github/workflows/mutation.yml`, `.mutant.yml`).

## Dependency Layers ([Archspec.rb](../Archspec.rb), [ADR 0011](adr/0011-archspec-layers.md))
Top-down only (`bundle exec archspec check --check-todo`; `archspec_todo.yml` stays empty):
1. `interface`: `app/controllers`, `app/components`, `app/helpers`
2. `application`: `app/services`, `app/forms`, `app/jobs`, `lib/orchestration`, `lib/evaluation`, `lib/tasks/**/*.rake`
3. `tools`: `app/tools` (LLM tools exposed to agents)
4. `persistence`: `app/repositories` (all DB I/O for `lib/orchestration`; [ADR 0020](adr/0020-persistence-layer-and-service-results.md)); `GoogleOauthTokenRepository` is the exception, googleauth's token store for `lib/emails` ([ADR 0025](adr/0025-google-oauth-tokens-in-an-encrypted-table.md))
5. `domain`: `app/models`
6. `infra`: `lib/emails`, `lib/embeddings`, `lib/async`, `lib/telemetry`

Component boundaries: `orchestration` cannot use `evaluation` (`Orchestration.prompt_resolver` injected in initializer); `orchestration_runtime` (`lib/orchestration`) cannot call AR directly; `forms` cannot enqueue or reference `RubyLLM`/`Emails`/`Embeddings`; `models` cannot enqueue.

## Subsystems & Data Flow
- **Orchestration & Ingestion:** `lib/orchestration/{agents,executors}/`, `app/models/orchestration/`, `app/repositories/orchestration/`. On-demand 6-step "Email Ingestion" pipeline (`config/pipelines/email_ingestion.json`) syncs Gmail/Yahoo INBOX, classifies (`Tags::Classifier` via `RubyLLM::Judge`), embeds tagged items, ingests attachments (`Document::IngestEmailAttachments`, settled failures in `Document::FailedFiles`), and classifies/embeds documents. See [orchestration.md](orchestration.md), [ADR 0013](adr/0013-email-ingestion-pipeline.md), [ADR 0023](adr/0023-ingestion-steps-in-pipeline.md).
- **Drive & Dedup:** Nightly `DriveDocumentsSync` (`Document::SyncDriveJob`) syncs `drive_folder_ids` via `DriveFileFetcher`, embeds via `Document::EmbedJob`, and flags near-duplicates (`Document::DetectDuplicates`, cosine >= 0.95, confirm/dismiss only). See [schemas.md](schemas.md), [ADR 0014](adr/0014-embedding-model.md).
- **Interviews & Export:** `Interviews::EmailExtractor` upserts `Interview` rows from `job_application` emails (not run by ingestion yet); exportable to private GitHub Gists ([connectors.md](connectors.md)).
- **Evaluations:** `app/{models,services,jobs}/evaluation/`, `lib/evaluation/`. Versioned prompts live in `evaluation_prompts` (`Evaluation::Prompt`), agents in `orchestration_agents`. See [evals.md](evals.md).
- **Connectors & Telemetry:** `lib/emails/` ([connectors.md](connectors.md)); `lib/async/` + `lib/telemetry/` ([telemetry.md](telemetry.md), [ADR 0022](adr/0022-opentelemetry-telemetry.md)).

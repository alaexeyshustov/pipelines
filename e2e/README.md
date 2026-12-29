# Playwright e2e

Browser tests against the Rails app (`RAILS_ENV=test`, port 3100). Separate from the RSpec `:js` system specs.

```sh
pnpm exec playwright install chromium   # once
pnpm build && bin/rails tailwindcss:build
RAILS_ENV=test bin/rails db:prepare
pnpm e2e            # headless
pnpm e2e:ui         # UI mode
```

The app is behind a login: the `setup` project (`auth.setup.ts`) runs `users:upsert` with a throwaway test user, signs in and saves the session for the `chromium` project; `teardown` removes the user. Specs that seed data must remove it again (the test database is shared with RSpec).

## Data setup

Specs reset and seed the test database with `support/database.ts` (`resetAndSeed()` before, `cleanUp()` after) and check results in the browser, never in the database. The helper exports only these named steps, no general way to run Rails. `pnpm lint` enforces this: `no-restricted-imports` forbids `child_process` in `e2e/**/*.ts` except in `support/database.ts`, `auth.setup.ts` and `auth.teardown.ts`.

Playwright starts `bin/rails server` itself, or reuses one already on `E2E_PORT` (outside CI).

## Email ingestion run

`email-ingestion-run.spec.ts` runs the "Email Ingestion" pipeline from the UI and records `tmp/videos/email-ingestion-run.webm`. The server runs jobs (`E2E=1`, async adapter) and reads Gmail and Yahoo from `fixtures/mailbox.json` (`EMAIL_FIXTURES`, `Emails::Adapters::FixtureAdapter`). Classification and embeddings go to a local Ollama; the spec skips unless it has the models:

```sh
ollama pull qwen3:8b && ollama pull clef-flash && ollama pull qwen3-embedding:0.6b
OLLAMA_API_BASE=http://localhost:11434/v1 pnpm e2e email-ingestion-run   # OLLAMA_TEST_MODEL / OLLAMA_DECISION_MODEL override the models
```

The classifier (`RubyLLM::Judge`) needs a decision model (Clef); a chat model such as `qwen3:8b` is rejected.

The expected emails and attachments come from `fixtures/mailbox.json` (the messages of both mailboxes in the run's date range), so adding a message there needs no change to the spec. After the run the spec checks, in the UI: no item `failed` in the classify, embed and ingest outputs, as many embedded as tagged emails and documents, one `/emails` row per message with status `tagged` or `untagged`, and `/documents` listing exactly the attachments of the tagged emails. Each compared list must also be non-empty (`support/assertions.ts`, `nonEmpty`), so an empty fixture or date range fails instead of passing as `[]` equal to `[]`. The run must therefore tag at least one email with an attachment and at least one document. Which tags the model picks varies and is not checked.

## Screenshots

`pnpm screenshots` captures every ViewPrimitives primitive (`/rails/view_components/ui/*`) and a few fake-data pages (`/rails/view_components/pages/*`) into `tmp/screenshots/{primitives,pages}`. The previews live in `spec/components/previews/`; the components in `lib/view_primitives/`.

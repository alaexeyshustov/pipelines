# Workflow Pipelines

A Rails 8.1 multi-agent pipeline management system. Integration with Gmail and Yahoo Mail.

## Stack

- **Ruby 4.0 / Rails 8.1**
- **SQLite** + **sqlite-vec** via the **neighbor** gem — persistence and vector embeddings
- **RubyLLM** — multi-provider LLM client (Mistral, OpenAI, Gemini, Anthropic)
- **Async** — concurrent email fetching
- **dry-cli** — CLI interface
- **Falcon** — web server (replaces Puma due to Ruby 4.0 compatibility)
- **AASM** — state management for interviews
- **Tailwind CSS** + **Turbo** + **Stimulus** — frontend stack

---

## Prerequisites

- Ruby 4.0 (`rbenv install 4.0.10`)
- SQLite 3 with dev headers (`brew install sqlite` / `apt-get install libsqlite3-dev`)
- At least one LLM API key (Mistral is the default), or a local Ollama (see [docs/local_models.md](docs/local_models.md))

---

## Setup

```bash
bundle install
bundle exec rails db:schema:load
cp .env.example .env   # then fill in your keys
```

### Environment variables

```dotenv
# LLM — at least one required
MISTRAL_API_KEY=
OPENAI_API_KEY=
GEMINI_API_KEY=
ANTHROPIC_API_KEY=
OLLAMA_API_BASE=          # optional local models, e.g. http://localhost:11434/v1; use ids like ollama/qwen3 (docs/local_models.md)

# Vector search (Ollama; `ollama pull qwen3-embedding:0.6b`). Production uses EMBEDDING_MODEL=mistral-embed (ADR 0014).
OLLAMA_API_BASE=http://localhost:11434/v1
EMBEDDING_MODEL=ollama/qwen3-embedding:0.6b

# Email providers to activate (comma-separated)
MAIL_PROVIDERS=gmail,yahoo

# Gmail and Drive: the Google OAuth client (the token is stored encrypted in the database, see below)
GMAIL_API_CLIENT_ID=xxxx.apps.googleusercontent.com
GMAIL_API_CLIENT_SECRET=

# Yahoo IMAP — required if yahoo is in MAIL_PROVIDERS (YAHOO_API_KEY is the Yahoo app password)
YAHOO_USERNAME=you@yahoo.com
YAHOO_API_KEY=xxxx-xxxx-xxxx-xxxx

# How far back to scan on first run (default: 3 months)
LOOKBACK_MONTHS=3

# Data export
GITHUB_TOKEN=
GIST_ID=              # hex id of an existing secret Gist; web/orchestration exports require it, the CLI creates a new Gist if omitted
```

---

## Gmail OAuth setup

The first time you run against Gmail you need to authorize the app:

1. Create a project in [Google Cloud Console](https://console.cloud.google.com).
2. Enable the **Gmail API**.
3. Create an **OAuth 2.0** client and set `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET` in `.env`.
4. Run the guided setup (or use Settings → Connect Gmail):

```bash
bin/pipeline setup --providers=gmail
```

A browser window opens for authorization. The token is stored encrypted in the database (`google_oauth_tokens`), so it needs Rails encryption keys (see [gotchas](docs/claude/gotchas.md)). Restart the web and jobs processes after re-authorizing or switching Google accounts.

---

## Upgrading

From the file-based Gmail and Yahoo setup:

1. Rename `YAHOO_APP_PASSWORD` to `YAHOO_API_KEY` in `.env`. Without that, Yahoo is silently skipped.
2. Set `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`, and run `bin/rails db:migrate`.
3. Run `bin/pipeline setup --providers=gmail`, then `bin/pipeline setup --providers=drive`.
4. Delete `credentials.json`, `token.yaml` and `drive_token.yaml`, which hold plaintext refresh tokens, and remove the `*_PATH` variables from `.env`.
5. Restart the web and jobs processes after re-authorizing.

---

## Yahoo setup

1. Go to your Yahoo Account Security settings.
2. Generate an **app password** for Mail + Other device.
3. Set `YAHOO_USERNAME` and `YAHOO_API_KEY` (the app password) in `.env`.
4. Test with `bin/pipeline test --providers=yahoo`.

---

## Google Drive setup

Drive sync needs its own `drive.readonly` authorization (stored in the database under the `drive` key, apart from the `gmail` one).
With `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET` set, run `bin/pipeline setup --providers=drive`; running it again replaces a stored Drive token.

---

## CLI

The pipeline is driven from `bin/pipeline`.

```
bin/pipeline test    [--providers=...]    Test connectivity to mail providers
bin/pipeline setup   [--providers=...]    Interactive provider setup
bin/pipeline upload_gist                  Export interviews table to a GitHub Gist as CSV
```

### Examples

```bash
# Export interview tracker to Gist
bin/pipeline upload_gist --filename=jobs.csv
```

---

## How the pipeline works

Pipelines are configured and run from the web UI (`/orchestration/pipelines`). The seeded `Email Ingestion` pipeline syncs new Gmail/Yahoo INBOX mail into `Email`, then tags and embeds it and ingests the attachments of tagged emails into documents (ADR 0018). It runs on demand from the pipeline page: pick the mailboxes and, optionally, a date range; without dates each mailbox continues from where its last sync stopped. Interview rows are not extracted from `job_application` emails by this pipeline.

---

## Web UI

Start the server:

```bash
bin/rails server
# or: bundle exec falcon serve
```

| Route | Description |
|---|---|
| `GET /` | Chat history list |
| `GET /chats/:id` | Chat detail — messages, tool calls, thinking tokens |
| `GET /interviews` | Track company/role status and progress |
| `GET /orchestration/pipelines` | Configure and run automated pipelines |
| `GET /orchestration/actions` | Manage atomic pipeline actions |
| `GET /up` | Health check |

---

## Docker (production image)

The root `Dockerfile` builds the production image (Kamal uses it too). `compose.yaml` runs it locally as a smoke test: `web` (Falcon, runs `db:prepare` on start) and `jobs` (`bin/jobs`) share the `storage` volume.

```bash
cp .env.docker.example .env.docker   # fill in SECRET_KEY_BASE, ADMIN_EMAIL, ADMIN_PASSWORD and an LLM key
docker compose up --build            # builds linux/amd64; web on 127.0.0.1:3000 only
curl -i http://127.0.0.1:3000/up     # 200 once booted
docker compose run --rm web bin/rails runner 'p ActiveRecord::Base.connection.select_value("select vec_version()")'
docker compose --profile ollama up   # optional local embeddings (see compose.yaml)
```

The whole app is behind a login. `ADMIN_EMAIL` and `ADMIN_PASSWORD` define the single user; the seeds create it, but they only run when `db:prepare` creates the database. On an existing `storage` volume, or to change the password, run `docker compose run --rm web bin/rails users:upsert`.

To check the image carries no secrets: `docker run --rm --entrypoint ls pipelines:latest -a /app`.

---

## Sandbox

Per-issue Podman sandboxes for Claude Code live in `.sandbox/`; see [ADR 0001](.sandbox/docs/adr/0001-podman-sandbox-for-github-issues.md).

---

## Development

```bash
# Setup
bin/setup

# Lint
bundle exec rubocop --parallel

# Type checks
bundle exec steep check

# Tests
bundle exec rspec

# Security scan
bundle exec brakeman --no-pager

# Code quality
bundle exec rubycritic .
```

Tests use VCR cassettes for all external API calls — no live network traffic in CI.

---

## Project structure

```
app/
  models/
    interview.rb                 Company/role tracker
    orchestration/               Pipeline, Step, Action, and run models
    chat.rb / message.rb         LLM conversation history (RubyLLM)
    tool_call.rb / model.rb
  agents/                        RubyLLM::Agent subclasses
    emails/                      Classify
    records/                     Store, Normalize, Reconcile
  tools/                         RubyLLM::Tool implementations
  controllers/
    chats_controller.rb
    interviews_controller.rb
    orchestration/
      pipelines_controller.rb
      actions_controller.rb

lib/
  emails/                        Gmail + Yahoo adapters, OAuth flow

bin/pipeline                     CLI entry point (dry-cli)
docs/
  schemas.md                     DB schema quick reference
  rbs.md                         RBS signature conventions
sig/                             .rbs type signatures
spec/                            RSpec test suite
```

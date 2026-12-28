# Pipelines

Rails 8.1 / Ruby 4.0 personal email, document, and multi-agent pipeline app backed by SQLite (FTS5 + `sqlite-vec` via `neighbor`), RubyLLM, ViewComponent + Tailwind + Turbo + Stimulus, Falcon, and Solid Queue.

## Prerequisites & Setup

- Ruby 4.0 (see `.ruby-version`), SQLite 3 dev headers, pnpm.
- At least one LLM API key (Mistral default) or local Ollama ([docs/local_models.md](docs/local_models.md)).

```bash
bin/setup                            # bundle install, db:schema:load, assets
cp .env.docker.example .env          # or create .env with required keys
```

Key environment variables:
- **LLMs:** `MISTRAL_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, `OLLAMA_API_BASE` (default `http://localhost:11434/v1`), `EMBEDDING_MODEL` (default `ollama/qwen3-embedding:0.6b`; prod: `mistral-embed`, [ADR 0014](docs/adr/0014-embedding-model.md)).
- **Email & Drive:** `MAIL_PROVIDERS=gmail,yahoo`, `EMAIL_BACKFILL_DAYS=90`, `GMAIL_API_CLIENT_ID`, `GMAIL_API_CLIENT_SECRET` (Gmail and Drive tokens are stored encrypted in the DB), `YAHOO_USERNAME`, `YAHOO_API_KEY` (the Yahoo app password). Setup & hardening details: [docs/connectors.md](docs/connectors.md).
- **Export:** `GITHUB_TOKEN` (`gist` scope), `GIST_ID` (hex id of an existing private Gist).
- **Auth:** `ADMIN_EMAIL`, `ADMIN_PASSWORD` (default-deny login; run `bin/rails users:upsert` to create or reset the single user).

**Upgrading from the file-based Gmail/Yahoo setup:** rename `YAHOO_APP_PASSWORD` to `YAHOO_API_KEY`; set `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`; run `bin/rails db:migrate`, then `bin/pipeline setup --providers=gmail` and `--providers=drive`; delete `credentials.json`, `token.yaml` and `drive_token.yaml` (plaintext refresh tokens) and the `*_PATH` variables; restart web and jobs.

## Running & CLI

```bash
bin/dev                              # Falcon web + JS/CSS watchers
bin/jobs                             # Solid Queue worker
bin/pipeline run --pipeline ID|NAME [--step ID|NAME] [--inline] [key=value ...]
bin/pipeline setup --providers=gmail|drive
bin/pipeline test  --providers=gmail,yahoo
bin/pipeline upload_gist [--filename=jobs.csv] [--gist_id=...]
```

Web UI (`GET /` home, `/chats`, `/documents`, `/search`, `/tags`, `/interviews`, `/orchestration/pipelines`, `/evaluation`, `/settings/email_connectors`, `/jobs`, `/monitoring`; `/up` health check). On-demand **Email Ingestion** pipeline ([ADR 0023](docs/adr/0023-ingestion-steps-in-pipeline.md)) syncs Gmail/Yahoo INBOX mail, tags/embeds it, and ingests attachments.

## Docker

```bash
cp .env.docker.example .env.docker   # set SECRET_KEY_BASE, ADMIN_EMAIL, ADMIN_PASSWORD, LLM key
docker compose up --build            # linux/amd64; web on 127.0.0.1:3000
docker compose --profile ollama up   # optional local embeddings
docker compose run --rm web bin/rails users:upsert
```

## Documentation & Development

- Agent instructions, full check suite, and subsystem index: [AGENTS.md](AGENTS.md)
- Architecture & layers: [docs/architecture.md](docs/architecture.md), [Archspec.rb](Archspec.rb), [docs/adr/README.md](docs/adr/README.md)
- Per-issue Podman sandboxes: [sandbox ADR 0001](.sandbox/docs/adr/0001-podman-sandbox-for-github-issues.md), [.sandbox/docs/sandbox-network.md](.sandbox/docs/sandbox-network.md)
- E2E tests: [e2e/README.md](e2e/README.md) · Document eval cases: [evals/README.md](evals/README.md)

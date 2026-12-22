# Gotchas

## ArchSpec reflection facts (`archspec_facts/`)
`archspec check` fails with `facts.stale` when any reflection input (`app/models/**/*.rb`, `config/**/*.{rb,yml,yaml}`, `Gemfile`, `Gemfile.lock`, `RAILS_ENV`) changed. Regenerate and commit:
```sh
bundle exec archspec reflect --environment test
```
- Never run bare `archspec check --reflect` (defaults to `development`); always use `RAILS_ENV=test`. CI runs plain `check` without booting Rails.
- Dependabot bundler PRs auto-reflect via `.github/workflows/dependabot_archspec_facts.yml` (after that commit Dependabot stops rebasing; comment `@dependabot recreate` on conflict).

## SQLite FTS5 migrations
Never use `remove_column` or `change_column_*` on FTS-indexed tables (`emails`, `documents`): SQLite table rebuilds silently drop `*_fts_*` triggers. Use `add_column` or raw `ALTER TABLE ... DROP COLUMN` (dropping indexes on that column first).

## Active Record Encryption (`EmailConnector#configuration`, `GoogleOauthToken#token`)
- Dev/prod read `active_record_encryption` keys from `config/credentials.yml.enc` (`RAILS_MASTER_KEY` in prod); missing keys raise on every `EmailConnector` read/write. Test uses fixed non-secret keys in `config/environments/test.rb`.
- Recreate lost `config/master.key`: delete `config/credentials.yml.enc`, run `bin/rails db:encryption:init`, paste into `bin/rails credentials:edit`.
- Gmail and Drive OAuth tokens live encrypted in `google_oauth_tokens` (keys `gmail`/`drive`); an undecryptable token raises `Emails::NotConfigured`. The OAuth client comes from `GMAIL_API_CLIENT_ID`/`GMAIL_API_CLIENT_SECRET`.

## Steep (`Steepfile`, `.claude/hooks/steep_check.sh`)
- Checks `lib/`, `app/jobs`, `app/models`, `app/repositories`, `app/services`, `app/tools`. `Steepfile` `ignore` list may only shrink.
- Run with `--jobs 2` in sandbox VMs (default spawns ~250 MB/CPU and can OOM). If `rbs collection install` fails intermittently, retry once.
- `rbs_collection.yaml` ignores `ruby_llm` (`sig/shims/ruby_llm*.rbs` types our surface). After `rbs collection update`, revert unrelated `revision: main` bumps in `rbs_collection.lock.yaml`, run `rbs collection install`, and check for duplicate-declaration errors.

## Rigor (`.rigor.dist.yml`, `.rigor-baseline.yml`)
- Infers types across all `app/` and `lib/` (incl. controllers/forms/components Steep skips). Never run `rigor sig-gen --write`.
- Before first run and after `db/structure.sql` changes: `bundle exec rbs collection install && bundle exec ruby script/rigor_schema.rb`.
- Baseline may only shrink (`bundle exec rigor baseline regenerate` only after fixing entries or bumping `rigortype`). Rigor ignores `# steep:ignore`.
- If a shim duplicates a collection method, Steep may pass lazily while Rigor fails with `rbs.coverage.definition-build-failed`; convert the shim to an overload (`| ...`).

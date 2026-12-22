# Gotchas

## ArchSpec reflection facts (`archspec_facts/`)

`archspec check` fails with `facts.stale` when an input of `archspec_facts/rails.yml` changed since it was generated (inputs are tracked by digest). Regenerate and commit it in the same change:

```sh
bundle exec archspec reflect --environment test
```

- Inputs: `app/models/**/*.rb` (associations, validators, concerns), `config/**/*.{rb,yml,yaml}`, `Gemfile`, `Gemfile.lock`, and `RAILS_ENV`. A gem bump alone makes the facts stale.
- No other ENV is captured, so a model whose associations depend on ENV is reflected with the test environment's values.
- `bundle exec archspec check --reflect` refreshes stale facts before checking, but boots `development` by default; prefix it with `RAILS_ENV=test` (the committed facts are for `test`, and a worktree may have no development DB).
- CI runs plain `check` and never boots the app, so stale facts fail CI rather than being regenerated there.
- Dependabot bundler PRs are the exception: `.github/workflows/dependabot_archspec_facts.yml` reflects and pushes the facts to the PR branch (needs the `ARCHSPEC_FACTS_TOKEN` Dependabot secret). After that commit Dependabot stops rebasing; on a conflict, comment `@dependabot recreate`.

## Active Record Encryption (`EmailConnector#configuration`, `GoogleOauthToken#token`)

- `EmailConnector` encrypts `configuration` (Yahoo app password). Development and production read `active_record_encryption` (`primary_key`, `deterministic_key`, `key_derivation_salt`) from `config/credentials.yml.enc`; without them every `EmailConnector` read or write raises.
- Setup: if `config/master.key` (gitignored) is lost, delete `config/credentials.yml.enc`; `bin/rails credentials:edit` then creates a new key and file. Generate the keys with `bin/rails db:encryption:init` and paste its output into `bin/rails credentials:edit`. Production sets `RAILS_MASTER_KEY`.
- The test environment uses fixed, non-secret keys in `config/environments/test.rb`, so specs and CI need no master key.
- `GoogleOauthToken` encrypts `token`: the Gmail and Drive OAuth tokens, keyed `gmail` / `drive` and shared by every Gmail connector. A token that cannot be decrypted (missing or rotated key) raises `Emails::NotConfigured`, so the mail sync skips. The OAuth client comes from `GMAIL_API_CLIENT_ID` / `GMAIL_API_CLIENT_SECRET`; there are no Gmail credential or token files.

## Steep (`Steepfile`, `.claude/hooks/steep_check.sh`)

- Steep checks `lib/`, `app/jobs`, `app/models`, `app/services` and `app/tools`. The `ignore` entries in `Steepfile` are known gaps: remove one when its files type-check, never add one to get a change through.
- A Claude Code `PostToolUse` hook runs `steep check` on each edited Ruby file in those paths (and on the Ruby file behind an edited `sig/app` or `sig/lib` signature), about 4 s per edit. Its errors arrive as context; it never blocks the edit.
- `rbs_collection.yaml` ignores `ruby_llm`: `sig/shims/ruby_llm*.rbs` types the API this app uses, and loading the collection's version too duplicates declarations. After `rbs collection update`, check `steep check` for `Different superclasses` / duplicate-declaration errors from newly added gems.
- `rbs_collection.yaml` tracks `revision: main`, so `rbs collection update` bumps unrelated revisions in `rbs_collection.lock.yaml`. Revert them and keep only the change you meant (e.g. a removed gem), then run `rbs collection install`.

## Rigor (`.rigor.dist.yml`, `.rigor-baseline.yml`)

- Rigor is a second static checker next to Steep (GH #171). It infers types from the code and checks all of `app/` and `lib/`, including controllers, forms and components that Steep skips. Steep keeps the coverage gate; never run `rigor sig-gen --write`, which writes into `sig/`.
- Before the first run, and after a `db/structure.sql` change: `bundle exec rbs collection install` and `bundle exec ruby script/rigor_schema.rb`. Without the collection Rigor reports dozens of bogus build failures; without `tmp/rigor/schema.rb` the activerecord plugin runs without column checks.
- Run `bundle exec rigor check`. The husky pre-commit hook runs `rigor check --incremental` (under 1 s warm) and regenerates the schema when `db/structure.sql` is newer. CI fails only on diagnostics not in `.rigor-baseline.yml`. The baseline only shrinks: fix new diagnostics (or add `# rigor:disable <rule>` on the line) rather than regenerating it. After fixing baselined ones, or after bumping the pinned `rigortype`, run `bundle exec rigor baseline regenerate` and check that the diff only removes entries.
- Rigor ignores `# steep:ignore`; lines that need it for Steep stay in the baseline.
- Steep builds RBS classes lazily, so a shim that duplicates a method the collection now declares can pass `steep check`. Rigor reports it as `rbs.coverage.definition-build-failed`. Make the shim an overload with `| ...` rather than deleting it.

# Plan: Gmail and Yahoo credentials from the `pipelines` Environment (extends GH #268)

**Status:** planned, architect-reviewed (2026-12-22); findings 1–11 adopted, plus the ADRs from 12
**Branch:** `feat/gh-268-inject-sandbox-credentials-at-the-egress-gateway`, in draft PR #434
**Background:** `docs/plans/gh-268-gateway-credential-injection.md`

## Scope

- **Gmail:** the app reads the OAuth client from `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`, and keeps the OAuth tokens in the database.
- **Removed, with no fallback:** `credentials.json`, `token.yaml`, `GMAIL_CREDENTIALS_PATH` and `GMAIL_TOKEN_PATH`.
- **Yahoo:** reads its IMAP app password from `YAHOO_API_KEY`.
- **Not touched:** `.sandbox/gateway` and the egress policy.

User decisions (2026-12-21):
- `YAHOO_API_KEY` is the Yahoo IMAP app password.
- Drop the Gmail files entirely rather than keep them as a fallback.
- Keep this work in PR #434 (the architect suggested a separate PR; declined).

**Order of work: 1 → 5 → 2 → 3 → 4.**
- Step 5 (the sandbox scrub) lands right after the table exists, before any real token can be written into the dev database.
- Step 2's host checks run only once Step 5 is in (architect #2).

## Facts checked (they decide the choices below)

- **Layers:** `lib/emails` is `infra`, the bottom layer (`archspec explain lib/emails/gmail_auth.rb`).
  - It can't reference `app/models` or `app/repositories`.
  - So a database-backed store has to be injected from `config/`, which Archspec doesn't scan.
  - There's a precedent: `config/initializers/orchestration.rb` sets `Orchestration.prompt_resolver = ...`.
- **Runtime Gmail and Yahoo have no connector:**
  - `ProviderRegistry#auto_load` calls `adapter_class.from_env` with no arguments. So `Email::InboxSync`, the `app/tools/emails/*` tools and `Emails.*` all use one account per provider, taken from ENV or server config.
  - The `EmailConnector` row is read only by the Settings **Test** button (`Emails::ConnectionTester`), which never falls back to ENV.
  - `Emails.configure` is called only in specs.
- **googleauth 1.17.8:**
  - `UserAuthorizer` uses the token store only through `load(id)`, `store(id, json)` and `delete(id)` (duck typing).
  - `get_credentials` registers an `on_refresh` hook that writes the refreshed token back through `store`.
  - It raises `CredentialsError` when the stored token's `client_id` differs from the configured client.
  - `ClientId.new(id, secret)` raises only on `nil`, not on blank values, and has no project field.
- **Rails 8.1:**
  - `upsert` serializes values through `type_for_attribute` (`insert_all.rb:247`), so encrypted attributes are encrypted on write. Step 1's ciphertext spec proves this.
  - Transactional fixtures pin one connection across threads (`lock_threads`), so the loopback-thread specs write inside the test transaction.
- **Sandbox:** `.worktreeinclude` copies `storage/development.sqlite3` into fresh sandbox clones and Claude worktrees.
  - It still lists `credentials.json` and `token.yaml`, which `init-worktree` skips anyway.
  - `config/master.key` is never copied (`config/*.key` is denied).
- **Cassettes:** none in `spec/cassettes` contain `<GMAIL_CLIENT_ID>` or `<GMAIL_CLIENT_SECRET>`, so renaming those VCR filters needs no cassette edits.
- **Stale references that predate this change:**
  - The README says `cp .env.example .env`, but `.env.example` doesn't exist. Left alone.
  - `YahooAdapter.setup` points at `bin/cli test`, which doesn't exist. The CLI is `bin/pipeline`.

## Decisions

1. **The token lives in a new table, `google_oauth_tokens`, not in the Gmail `EmailConnector` row.**
   - Columns: `key` (string, not null, unique index), `token` (text, not null), and timestamps.
   - Model: `GoogleOauthToken`, with `encrypts :token`.
   - Why not the connector row:
     - The runtime has no connector in scope.
     - Drive has no connector at all.
     - `normalize_configuration` slices keys and clears them when the provider changes.
     - CLI setup works today without any row.
     - With several Gmail connectors, "which row?" would be ambiguous.
   - Behaviour:
     - One grant is shared by every Gmail connector, as today (`docs/claude/gotchas.md:22`).
     - With no Gmail connector row, CLI setup and the runtime still work.
     - Deleting a connector doesn't delete the token, as today.
2. **Keys are `"gmail"` and `"drive"`.** `GmailAuth::USER_ID = "default"` goes, and `GmailAuth` takes `token_key:`. The keys match the `bin/pipeline setup --providers=` names, so the "no token" error can name the exact command to run.
3. **The store is `GoogleOauthTokenRepository`, in the persistence layer.**
   - It's a module with `self.load(key)`, `self.store(key, token)` (`upsert …, unique_by: :key`) and `self.delete(key)`, which is googleauth's duck type.
   - It's injected as `Emails::GmailAuth.token_store` from a new `config/initializers/emails.rb`, inside `to_prepare`, like `orchestration.rb`.
   - It can't live as methods on the model: `ActiveRecord::Base.delete` and the `store` DSL collide with the names googleauth needs.
4. **Concurrent writes: an atomic upsert, and the last write wins.**
   - A token refresh in the web and jobs processes can write at the same time. Both writes hold a valid access token.
   - Google doesn't rotate refresh tokens on refresh, and googleauth writes back the refresh token it already holds.
   - The unique index plus upsert rules out duplicate rows on a first insert.
   - **One case to document (architect #10):** after a re-authorization, a long-lived web or jobs process still holds the old grant, and writes it back on its next refresh (googleauth's `on_refresh` hook, plus adapters memoized in the registry, `lib/emails.rb:98-100`).
     - `FileTokenStore` does the same today.
     - The docs say: restart web and jobs after re-authorizing or switching Google accounts.
5. **A token that can't be decrypted raises `Emails::NotConfigured`.**
   - `load` rescues `ActiveRecord::Encryption::Errors::Configuration` and `ActiveRecord::Encryption::Errors::Decryption`, then raises `Emails::NotConfigured` naming the key and the error class, never the value.
   - Why: a database whose key is missing or rotated should behave like "no token". Examples are the Docker smoke test without `RAILS_MASTER_KEY`, or a lost key.
     - `EmailsList` then returns `skipped` (`lib/orchestration/executors/emails_list.rb:67`), as it does today with no `token.yaml`.
     - Sandbox clones *do* have the key (it's in the `pipelines` Environment). Step 5 handles them by scrubbing the copy, not by relying on this mapping (architect #8).
   - The mapping's direction is allowed: persistence sits above infra (`Archspec.rb:9-17`, `.agents/rules/repositories.md:14`). It also keeps ActiveRecord out of `lib/emails`.
6. **The OAuth client comes from ENV.**
   - `GmailAuth.from_env(token_key:, scope:)` builds `Google::Auth::ClientId.new(ENV["GMAIL_API_CLIENT_ID"], ENV["GMAIL_API_CLIENT_SECRET"])`.
   - A blank value counts as missing. It raises `Emails::NotConfigured, "Missing Google OAuth client: set GMAIL_API_CLIENT_SECRET"`, naming only the missing variables, never values.
   - **A nil `token_store` is a wiring bug, not a configuration gap (architect #4).**
     - It raises a plain error naming `config/initializers/emails.rb`. It must not raise `NotConfigured`, which would turn the bug into a quiet `skipped`.
     - `to_prepare` runs at boot in every context: `bin/pipeline` boots the environment first, and rake tasks need `:environment` to autoload `Emails`.
     - The nil-store spec stubs the reader (`allow(Emails::GmailAuth).to receive(:token_store).and_return(nil)`, as `spec/lib/orchestration/pipeline_runner_spec.rb:1344` does) rather than assigning nil, which would leak under random order.
     - The accessor gets a wiring comment, like `lib/orchestration.rb:2-6`.
   - The constructor is the seam: specs pass the real repository or a hash-backed fake. Only `from_env` reads the global, mirroring `PipelineRunner#initialize(…, prompt_resolver: Orchestration.prompt_resolver)`.
   - `GMAIL_API_PROJECT_ID` isn't read, and can stay in the Environment:
     - neither `ClientId` nor `UserAuthorizer` has a project;
     - a client owned by the project doesn't need `quota_project_id`, which would also require the `serviceusage` permission.
7. **Drive moves to the database too**, under key `"drive"` (open question 1).
   - `DRIVE_TOKEN_PATH` and `drive_token.yaml` go.
   - Keeping a file store for Drive alone would keep all of `GmailAuth`'s file code (`FileTokenStore`, `secure_token_file`).
   - Drive uses the same `GMAIL_API_*` client it reached through `credentials.json` before.
8. **The existing token: re-authorize once, with no import.**
   - googleauth refuses a stored token issued to a different client ID, so an import works only if the 1Password client is the same one as in `credentials.json`.
   - An import would be one-off code whose specs live on afterwards.
   - Re-authorizing takes two browser consents: Gmail, then Drive.
9. **Forgetting a token: `GmailAuth.forget(token_key)` (architect #3).**
   - A class method that deletes one key through the injected store, so only `GmailAuth` touches `token_store`.
   - Why it's needed: `interactive_credentials` returns any stored token (`gmail_auth.rb:59`). Gmail CLI setup resets first (`bin/pipeline:72-75`), but Drive setup doesn't (`bin/pipeline:65-66`).
   - Without the token files, a dead Drive token (a rotated client, or an expired "Testing"-app refresh token) could otherwise never be replaced.
   - `DriveFileFetcher.setup` calls `GmailAuth.forget("drive")` before the interactive flow.

   **`reset`** (`GmailSession.reset`, called before CLI setup):
   - calls `GmailAuth.forget("gmail")`, so only the `"gmail"` row is deleted;
   - doesn't need the client ENV, and doesn't revoke at Google (as today);
   - logs `✓ Stored Gmail token cleared`.
10. **Controller:** `setup` rescues only `Emails::NotConfigured`.
    - `FILE_QUOTING_ERRORS`, the `MultiJson`/`JSON`/`SystemCallError` rescues and the class-only log branch existed for the file, so they go.
    - The `NotConfigured` messages hold variable names only.
11. **Yahoo:** the password is `opts[:password] || ENV["YAHOO_API_KEY"]`, with no `YAHOO_APP_PASSWORD` fallback. The username stays `opts[:username] || ENV["YAHOO_USERNAME"]`.
    - `YAHOO_USERNAME` stays required, because runtime Yahoo reads only ENV (see Facts checked).
    - In the sandbox that doesn't matter: IMAP on port 993 can't pass the HTTP egress gateway. This is recorded as a limitation, not solved.
12. **Sandbox guards:**
    - The `init-worktree` skip list and the `managed-settings.json` read denies for `credentials.json` and `*token.yaml` stay as harmless defence, since old files may still sit in the primary checkout. Their tests are unchanged.
    - `.worktreeinclude` drops `credentials.json` and `token.yaml`.
    - `.gitignore` and `.dockerignore` keep their entries.
    - **Sandbox clones never get a usable Google token** (user's call 2026-12-22, option A; see Step 5).
      - Why: `RAILS_MASTER_KEY` is in the `pipelines` Environment, so every agent can decrypt anything in its copy of the dev database.
      - So `init-worktree` scrubs `google_oauth_tokens` in the copy it makes.
      - Storing the token in the database is still the right place. The risk is only the key and the copy travelling together.
      - `email_connectors` stays decryptable in sandboxes, as it is today. That's no new exposure: agents get `YAHOO_API_KEY` anyway, and it's out of scope here.
      - Host Claude Code worktrees (`.claude/worktrees/*`) also get the dev database through `.worktreeinclude`, and they aren't scrubbed. This is out of scope on purpose: they run on the host with no read denies and can already read `config/master.key`, so there's no new exposure.
13. **VCR:**
    - The `<GMAIL_CLIENT_ID>`/`<GMAIL_CLIENT_SECRET>` filters move to `GMAIL_API_CLIENT_ID`/`GMAIL_API_CLIENT_SECRET`.
    - `GMAIL_ACCESS_TOKEN` stays.
    - Yahoo gets no filter: IMAP isn't HTTP, so neither WebMock nor VCR records it.

## Steps

### 1. Token table, model and repository

**Files:**
- `db/migrate/20261221090000_create_google_oauth_tokens.rb` and `db/structure.sql` (not scanned by Archspec).
- `app/models/google_oauth_token.rb` (domain): `encrypts :token`.
- `app/repositories/google_oauth_token_repository.rb` (persistence). It references `Emails::NotConfigured`, an infra class, which this layer may use.
- `sig/app/models/google_oauth_token.rbs` and `sig/app/repositories/google_oauth_token_repository.rbs`. `spec/sig/mirror_spec.rb` requires both.

**Red first:** `spec/repositories/google_oauth_token_repository_spec.rb`:
- `load` returns nil for an unknown key.
- `store` then `load` returns the same JSON.
- Storing twice leaves one row, holding the newer token.
- `delete("gmail")` keeps the `"drive"` row. Deleting a missing key does nothing.
- The raw value from `SELECT token FROM google_oauth_tokens` doesn't contain the refresh token. The token is ciphertext at rest, which proves `upsert` encrypts.
- A row inserted as plaintext with raw SQL makes `load` raise `Emails::NotConfigured`.

**Acceptance:**
- The spec is green.
- `db/structure.sql` has the table and its unique index.
- `archspec_facts/` and `tmp/rigor/schema.rb` are regenerated.

### 2. Gmail and Drive OAuth: client from ENV, token in the database

This is the largest step. It can't be split without a temporary shim, because Gmail and Drive share `GmailAuth`'s constructor.

**`lib/emails/gmail_auth.rb`** (infra):
- Adds `CLIENT_ENV`, `class << self; attr_accessor :token_store; end` and `self.from_env(token_key:, scope:)`.
- The constructor becomes `initialize(client_id:, token_store:, token_key:, scope:, output: $stderr, accept_timeout: ACCEPT_TIMEOUT)`.
- Drops `USER_ID`, `secure_token_file`, `token_store(writable:)`, the `writable:` parameter and the `file_token_store` require.
- The missing-token error becomes "No stored Google token for `<key>`: run `bin/pipeline setup --providers=<key>`".

**`config/initializers/emails.rb`** (new, not scanned): `Rails.application.config.to_prepare { Emails::GmailAuth.token_store = GoogleOauthTokenRepository }`.

**`lib/emails/gmail_auth.rb`**, continued:
- Adds `self.forget(token_key)` (D9).
- Adds the nil-store error (D6).

**`lib/emails/not_configured.rb`:** the comment still says "Gmail credentials file"; update it (architect #11).

**`lib/emails/adapters/gmail_session.rb`** (infra) becomes class methods only. Optionally make it a `module`, since it no longer has instances. Also drop its `require "googleauth/stores/file_token_store"` (architect #11).
- `TOKEN_KEY = Emails::GMAIL`.
- `auth_from_env` calls `GmailAuth.from_env(token_key: TOKEN_KEY, scope: SCOPE)`.
- `from_env` returns `GmailAdapter.new(auth: auth_from_env)`, after `on_init`.
- `reset` follows Decision 9. `setup` tells you to set `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`.
- Drops `paths_from_env`, `token_path_from_env`, `initialize`, `#authorize` and `#auth`.

**`lib/emails/adapters/gmail_adapter.rb`** (infra): `initialize(auth:)`, and `authorize` returns `@auth.credentials`.

**`lib/emails/adapters/drive_file_fetcher.rb`** (infra):
- `TOKEN_KEY = "drive"`.
- `from_env` builds `GmailAuth.from_env(token_key: TOKEN_KEY, scope: SCOPE)`, calls `credentials` eagerly, and maps `Emails::NotConfigured` to `DriveFileFetcher::NotConfigured`.
- `setup` calls `GmailAuth.forget(TOKEN_KEY)`, then runs the interactive flow, and returns void.
- Drops `credentials_path` and `token_path`.
- `token_provider` (`drive_file_fetcher.rb:55-62`) takes the eagerly loaded credentials instead of loading lazily, and refreshes them when they've expired. Its comment is updated (architect #11).
  - The first implementation kept `token_provider(auth)` and decrypted twice. Critique #3 found this; it's fixed in the follow-up.

**`bin/pipeline`** (not scanned):
- The Drive branch prints `Drive token saved.`
- The `AuthorizationError` hint becomes "Run `bin/pipeline setup --providers=<provider>` to re-authorize."

**`app/controllers/settings/email_connectors_controller.rb`** (interface): follows Decision 10.

**`app/models/email_connector.rb`** (domain): only the `ALLOWED_CONFIGURATION` comment changes, to "its OAuth client is server config (GMAIL_API_*) and its token is a GoogleOauthToken".

**Signatures:**
- `sig/lib/emails/gmail_auth.rbs`, `sig/lib/emails/adapters/gmail_session.rbs`, `gmail_adapter.rbs` and `drive_file_fetcher.rbs`.
- `sig/shims/external_gems.rbs`:
  - add `interface Google::Auth::_TokenStore` (`load`, `store`, `delete`);
  - add `ClientId`'s `def initialize: (String id, String secret) -> void`;
  - type `UserAuthorizer#initialize` to take a `_TokenStore`;
  - remove `Stores::FileTokenStore` and `ClientId.from_file`.

**Spec support:**
- `spec/support/gmail_helpers.rb`:
  - `setup_gmail` sets `GMAIL_API_CLIENT_ID=test_client_id.apps.googleusercontent.com`. It must equal the stored token's `client_id`, because googleauth rejects a mismatch.
  - `setup_gmail` also sets the secret, and stores the token through the repository under `"gmail"`.
  - A `with gmail client from env` shared context, with overridable `gmail_client_id` and `gmail_client_secret` lets, replaces `with gmail paths from env`.
  - The per-process token files go.
- Delete `spec/fixtures/files/gmail_credentials.json`.
- `spec/support/vcr.rb`: Decision 13.

**Red first:**
- `spec/lib/emails/gmail_auth_spec.rb`:
  - `.from_env` raises `NotConfigured` naming each unset or blank variable, and never includes the secret value.
  - `.from_env` raises `NotConfigured` when `token_store` is nil.
  - `authorization_url` carries `client_id=<ENV value>`.
  - `#credentials` with no row raises `NotConfigured` naming the key and the setup command, without opening a socket or a browser.
  - `#exchange_code` stores under its own key and leaves `"drive"` alone.
  - A refresh writes back: with an expired token and a stubbed `oauth2.googleapis.com/token`, `fetch_access_token!` leaves the row holding the new access token and the original refresh token.
- `spec/lib/emails/gmail_auth_hardening_spec.rb`: drop the file-mode examples. The loopback examples assert that the token is in the database.
- `spec/lib/emails/adapters/gmail_session_spec.rb`:
  - `.from_env` works with the ENV client, a database token and `EmailConnector.count == 0`.
  - `.from_env` raises `NotConfigured` without the client.
  - `.reset` deletes `"gmail"`, keeps `"drive"`, and works without the client ENV.
  - `.setup` runs interactive authorization under `"gmail"`.
- `spec/lib/emails/adapters/gmail_adapter_spec.rb`: rewrite the `.from_env` and `.reset` examples.
- `spec/lib/emails/adapters/drive_file_fetcher_spec.rb`:
  - Without the ENV client, or with only a `"gmail"` row, `from_env` raises `DriveFileFetcher::NotConfigured`.
  - `.setup` authorizes `drive.readonly` under `"drive"`.
- `spec/config/emails_spec.rb` (new): `Emails::GmailAuth.token_store` is `GoogleOauthTokenRepository`.
- `spec/requests/settings/email_connectors_spec.rb`:
  - The setup redirect carries an ENV `client_id` that differs from the old fixture file's, so this is red today.
  - With `GMAIL_API_CLIENT_SECRET` unset, setup redirects to edit with "Gmail is not configured on the server. Check the server logs." It logs `Gmail setup failed: Emails::NotConfigured`, and neither the body nor the log contains a configured value.
  - The callback stores a `"gmail"` row.
  - A wrong state stores no row. This replaces "does not write a token file".
  - The "missing", "malformed" and "cannot be read" credentials-file contexts go.
- These need no change:
  - `spec/lib/emails_spec.rb` and `spec/lib/emails/connection_tester_spec.rb` use path keys only as arbitrary data, so renaming them is optional.
  - `spec/models/email_connector_spec.rb:43` stays: it still proves that stale path keys are dropped.

**Acceptance:**
- The suite is green.
- `git grep -nE "GMAIL_CREDENTIALS_PATH|GMAIL_TOKEN_PATH|DRIVE_TOKEN_PATH|FileTokenStore|file_token_store|credentials_path|token_path" -- app lib bin sig config` prints nothing.
- `archspec_facts/` is regenerated again, because the new initializer is a facts input (`docs/claude/gotchas.md:11`).
- On the host, which the user checks **only after Step 5 is in**:
  - `bin/pipeline setup --providers=gmail` and `--providers=drive` each create a row;
  - running Drive setup again with a stored row still starts the browser flow;
  - `bin/pipeline test --providers=gmail` passes.

**Added specs (architect #3, #4):**
- `drive_file_fetcher_spec.rb`: with a stored `"drive"` row, `.setup` still starts the flow (`InteractiveAuthorizationRequired` in test).
- `gmail_auth_spec.rb`:
  - `.forget("drive")` keeps `"gmail"`;
  - a nil store raises the wiring error, not `NotConfigured`.

### 3. Yahoo: `YAHOO_API_KEY`

**Files:**
- `lib/emails/adapters/yahoo_adapter.rb` (infra):
  - `from_env` follows Decision 11, using `.presence`: a blank `YAHOO_USERNAME` or `YAHOO_API_KEY` counts as missing, as in D6 (architect #11).
  - The error becomes "Missing Yahoo credentials. Set YAHOO_USERNAME and YAHOO_API_KEY (the Yahoo app password)."
  - The `setup` text names `YAHOO_API_KEY` and `bin/pipeline test --providers=yahoo`.
- `sig/lib/emails/adapters/yahoo_adapter.rbs`, only if a signature changes.

**Red first:**
- `spec/lib/emails/adapters/yahoo_adapter_spec.rb`:
  - The password comes from `YAHOO_API_KEY` when the options lack it.
  - With only `YAHOO_APP_PASSWORD` set, it raises `NotConfigured` mentioning `YAHOO_API_KEY`.
  - Options win over ENV.
  - The stub at lines 361–362 uses the new name.
- `spec/requests/settings/email_connectors_spec.rb:559-563`: rename the variable. "Fails without falling back to the server's account" still holds.

**Acceptance:** `git grep -n YAHOO_APP_PASSWORD -- app lib bin spec config docs README.md ':!spec/lib/emails/adapters/yahoo_adapter_spec.rb'` prints nothing. The excluded spec names the old variable on purpose, to prove it's no longer read.

### 4. Docs, ignore lists and sweep

**Docs:**
- `README.md`:
  - The env block gets `GMAIL_API_CLIENT_ID`, `GMAIL_API_CLIENT_SECRET`, `YAHOO_USERNAME` and `YAHOO_API_KEY`.
  - Gmail setup: create the OAuth client, set the two variables, then run `bin/pipeline setup --providers=gmail` or use Settings → Connect Gmail. The token is stored encrypted in the database.
  - The Yahoo and Drive sections change to match.
- `docs/connectors.md`:
  - Gmail: the variables, the token table, and that `GMAIL_API_PROJECT_ID` is unused.
  - Yahoo: `YAHOO_API_KEY`, and `YAHOO_USERNAME` is required at runtime (the connector row feeds only the Settings test).
  - Limitation: in the sandbox, IMAP (993) can't pass the HTTP egress gateway.
- `docs/claude/gotchas.md:19,22`: encryption now also covers `google_oauth_tokens`, whose tokens are keyed `gmail`/`drive` and shared by all Gmail connectors.
- `docs/architecture.md:37,40`, `docs/schemas.md:133`, and a new `## google_oauth_tokens` section in `docs/schemas.md`.
- **Repository conventions (architect #9):** `GoogleOauthTokenRepository` returns a JSON string and serves an infra port, not orchestration. Say so in:
  - its doc comment;
  - one line in `.agents/rules/repositories.md`;
  - `docs/architecture.md:37`.
- **Re-authorizing:** `docs/connectors.md` says to restart web and jobs after re-authorizing or switching Google accounts (D4).
- **New app ADR, `docs/adr/0022-…`:**
  - Google tokens live in an encrypted table.
  - The OAuth client comes from ENV.
  - The store is injected from `config/`, the second case of ADR 0011's pattern.
- **Sandbox ADR 0004, Limitations:** `RAILS_MASTER_KEY` reaches agents, so they can decrypt their copy of the dev database. Hence the scrub described in ADR 0003.

**Ignore lists:** `.worktreeinclude` drops `credentials.json` and `token.yaml`.

**`.sandbox/` docs only:**
- `.sandbox/profiles/lib/claude/README.md`: see Step 5. The old sentence saying `storage/**` "stays readable because `config/*.key` is denied" is false, because the key reaches agents, so it is dropped (architect #8).
- `.sandbox/docs/sandbox-network.md`: add the IMAP limitation to the `YAHOO_API_KEY` bullet.
- The `.sandbox/test/*` files use `YAHOO_APP_PASSWORD` only as an arbitrary secret name, so they stay as they are.

**Acceptance:** `git grep -nE "credentials\.json|token\.yaml|GMAIL_CREDENTIALS_PATH|GMAIL_TOKEN_PATH|DRIVE_TOKEN_PATH|YAHOO_APP_PASSWORD"` matches only:
- `.gitignore` and `.dockerignore`;
- `.sandbox/bin/init-worktree`, `managed-settings.json`, its README and its tests;
- ADR 0001;
- `docs/plans/**` and `docs/research/**`;
- the arbitrary secret names in `.sandbox/test`;
- `docs/adr/0022-…`, whose Context section describes the old files;
- specs that use path keys only as arbitrary data (`spec/lib/emails_spec.rb`, `spec/lib/emails/connection_tester_spec.rb`, `spec/requests/documents_spec.rb`, `spec/models/email_connector_spec.rb`), and `yahoo_adapter_spec.rb`'s negative test (critique #6).

**Upgrade note (critique #6):** README and `docs/connectors.md` carry a short "Upgrading" note taken from the Rollout below:
- rename `YAHOO_APP_PASSWORD` to `YAHOO_API_KEY`;
- authorize Gmail, then Drive, again;
- delete `credentials.json`, `token.yaml` and `drive_token.yaml`, which hold plaintext refresh tokens.

### 5. Sandbox clones: scrub Google tokens from the copied dev database

Runs right after Step 1, before Step 2 (see Order of work).

**Files:**
- `.sandbox/scrubbed_tables` (new data file): one table name per line, starting with `google_oauth_tokens`, plus comments (architect #5).
- `.sandbox/bin/db_helper` / `db_helper.rb`: a new `scrub_database <path> <tables-file>` subcommand, using the Ruby `sqlite3` gem the helper already requires (`db_helper:5-7`). There's no host `sqlite3` CLI dependency and no SQL in bash (architect #6).
  - It opens the given file only.
  - For each listed table present, it runs `DELETE FROM "<table>"`, then a single `VACUUM`. The `VACUUM` rebuilds the file and drops the freelist and freeblocks: old upsert versions and deleted rows. `secure_delete` would be redundant.
  - It checkpoints and closes cleanly, so no `-wal` or `-shm` is left.
  - It exits non-zero on any error. Its messages name only the path and table, never a value.
- `.sandbox/bin/init-worktree`, `install_sandbox_files`. Fresh clones only, as the copy is.
  - **The copy is atomic, so an interruption can't leave an unscrubbed database (architect #1).** Today `clone_in_progress=false` is set before `install_sandbox_files` (`init-worktree:264-268`), and the reuse path never copies or scrubs.
    1. Stage each entry in a private host directory **outside the clone** (`mktemp -d` under `$TMPDIR`, mode 700). The original design used a temporary name beside the final path, but an interrupted run then left the unscrubbed copy inside the clone (the post-implementation tester found this). The staging directory is removed on exit and on TERM, HUP and INT. Scrub every regular `*.sqlite3` file in the staged entry, so a directory entry like `storage/` is covered too (architect #5).
       - **Refuse a symlinked source** (critique #1). `cp -R` copies a link as a link, and the scrub would then open the link's target in the primary checkout and empty its tables. Symlinked `*.sqlite3` files inside a directory entry are refused the same way. Both print a warning naming the path.
    2. Run `db_helper scrub_database` on the temporary file.
    3. Fail if a `-wal` or `-shm` is left next to it.
    4. `mv` it to the final path.
  - **Fail closed:** on any failure, remove the temporary file and its sidecars, and print `Warning: removed <path> from the clone: could not scrub its Google OAuth tokens`. Init still succeeds.
  - No output on success.

**Red first:**
- `.sandbox/test/db_helper_test.rb`, `scrub_database`. The fixture DB is in WAL mode. Insert a token row with marker A, overwrite it with marker B through an upsert, and add then delete another row. Then:
  - the listed table has 0 rows;
  - neither marker is anywhere in the file's bytes;
  - no `-wal` or `-shm` remains;
  - an unlisted table is untouched;
  - a listed table that's missing is a no-op;
  - a corrupt file makes it exit non-zero, with no marker in the output.
- `.sandbox/test/init_worktree_test.rb`:
  - The clone's copy is scrubbed, and the source DB keeps its row.
  - A DB without listed tables is otherwise intact: its other rows are equal. Byte equality isn't required, because `VACUUM` rewrites the file.
  - An entry that is a directory holding a `*.sqlite3` is scrubbed too.
  - A failing scrub (a corrupt DB file in the source) removes the copy, prints the warning naming the path, and init still succeeds.
  - While the scrub runs, the final path doesn't exist. Use a stub `db_helper` that checks this, or an equivalent hook.
  - No marker appears in stdout or stderr.
  - **Existing fixtures** that copy a fake text "sqlite" file (`init_worktree_test.rb:41-42,231,347`) switch to real SQLite files, because the fail-closed scrub would now delete them (architect #7).
- `spec/db/scrubbed_tables_spec.rb` (new app spec, architect #5): eager-load the models, and assert every table with `encrypted_attributes` is either in `.sandbox/scrubbed_tables` or on an explicit allowlist in the spec (`email_connectors`, per D12). A future encrypted table then fails CI until someone decides.

**Docs:**
- ADR 0003 (agent clones and per-box state): the copy is scrubbed atomically, using the tables file, and why (`RAILS_MASTER_KEY` reaches agents).
- `.sandbox/profiles/lib/claude/README.md`: `storage/**` is readable in the sandbox, and the tables listed in `.sandbox/scrubbed_tables` are emptied at clone time.

**Acceptance:**
- The `.sandbox` tests and `spec/db/scrubbed_tables_spec.rb` are green.
- `bash -n .sandbox/bin/init-worktree` passes.

## Rollout (the user does this once, after merge)

1. Put `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET` in `.env`, and rename `YAHOO_APP_PASSWORD` to `YAHOO_API_KEY` there. Without the rename, Yahoo silently becomes `skipped`.
2. Run `bin/rails db:migrate`.
3. Run `bin/pipeline setup --providers=gmail` (or use Settings → Connect Gmail), then `bin/pipeline setup --providers=drive`.
4. Delete `credentials.json`, `token.yaml` and `drive_token.yaml`, and remove the `*_PATH` variables from `.env`.

## Requirement → step

| Requirement | Step |
|---|---|
| OAuth client from `GMAIL_API_CLIENT_ID`/`SECRET`; `NotConfigured` when a variable is missing | 2 (D6) |
| What `GMAIL_API_PROJECT_ID` is for | D6 (nothing); docs in 4 |
| Token store in the database: where, keys, one vs several connectors, no row, concurrency | 1, 2 (D1–D5) |
| No `credentials.json`, `token.yaml`, `GMAIL_CREDENTIALS_PATH` or `GMAIL_TOKEN_PATH`; no fallback | 2, 4 |
| Moving the existing token | D8, Rollout |
| CLI interactive flow and web flow | 2 (`GmailSession.setup`, `bin/pipeline`, controller and request specs) |
| `DriveFileFetcher` | 2 (D7) |
| Migration, encryption, effect on existing data | 1; D5. No existing rows change: it's a new table, and `email_connectors` is untouched |
| `reset` without a file | 2 (D9) |
| Yahoo rename and fallback order; `YAHOO_USERNAME` | 3 (D11) |
| Setup text, errors, README, `docs/connectors.md`, specs | 2, 3, 4 |
| VCR filters | 2 (D13) |
| Sandbox skip list and denies | D12, 4 |
| Yahoo IMAP gateway limitation recorded | 4 |
| Sandbox clones never get a usable Google token (`RAILS_MASTER_KEY` reaches agents); atomic, fail-closed, list-driven | 5 (D12) |
| Drive can be re-authorized with no token file | 2 (D9 `forget`) |
| ADRs: app 0022, plus sandbox 0003/0004 updates | 4, 5 |
| RBS for every touched file | 1, 2, 3 |

## Checks

- `bin/rails db:migrate` (updates `db/structure.sql`), then `bundle exec ruby script/rigor_schema.rb`.
- `bundle exec archspec reflect --environment test` (models and config change); commit `archspec_facts/`.
- `COVERAGE=true bundle exec rspec`.
- `bundle exec rubocop` and `bundle exec archspec check --check-todo`.
- `bundle exec rbs -r optparse validate`, `bundle exec steep check` and `bundle exec bin/rbs_audit coverage --threshold=90`.
- `bundle exec rigor check`.
- `bundle exec brakeman --no-pager` (the controller changes).
- `for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done`.
- Not touched: `bundle-audit` (no Gemfile change) and `pnpm` (no JS).

## Open questions

1. ~~Does the Drive token move to the database too?~~ **Yes** (user, 2026-12-22): key `"drive"` (D7).
2. ~~Are the Rails encryption keys kept out of the `pipelines` Environment?~~ **No: `RAILS_MASTER_KEY` is in it.**
   - The user chose option A: `init-worktree` scrubs the tokens from the copy (D12, Step 5).
   - Rejected alternatives:
     - stop copying the dev database (sandboxes would lose the dev data);
     - remove the master key from the Environment (sandboxes could no longer read Rails credentials or encrypted columns);
     - a separate encryption key just for the token table (one more key to manage);
     - a separate SQLite database (heavy for one table).
   - Narrowing the gateway allowlist alone isn't enough: a decrypted token could still leave through an allowed write path, such as a push to this repository.
3. ~~Is `YAHOO_APP_PASSWORD` still in the `pipelines` Environment?~~ It's settled for the docs: ADR 0004 and `sandbox-network.md` no longer list it.
4. **Does `YAHOO_USERNAME` go into the `pipelines` Environment?** It isn't a secret, and the sandbox can't reach IMAP anyway. Default: leave it in `.env` only.
5. **The Docker smoke test:** `.env.docker.example` has no `RAILS_MASTER_KEY`, so tokens can't be encrypted there (the same already applies to `EmailConnector`). Default: leave the mail providers out of the smoke test.

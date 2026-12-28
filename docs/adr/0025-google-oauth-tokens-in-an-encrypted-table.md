# ADR 0025: Google OAuth tokens in an encrypted table

## Status
Accepted (GH #268)

## Context
Gmail and Drive read an OAuth client from `credentials.json` and kept their tokens in `token.yaml` and `drive_token.yaml`. Those files can't come from the `pipelines` 1Password Environment, which holds the client as `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`, and they are extra secrets on disk.

`lib/emails` is the infra layer (ADR 0011): it can't reference `app/models` or `app/repositories`. googleauth's `UserAuthorizer` takes a token store by duck typing (`load`, `store`, `delete`).

## Decision
- **The OAuth client comes from ENV.** `Emails::GmailAuth.from_env` reads `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`; a blank value counts as missing and raises `Emails::NotConfigured` naming only the variable. `GMAIL_API_PROJECT_ID` isn't read. No file or path variable remains, and there is no fallback.
- **The token lives in `google_oauth_tokens`**, one row per key (`gmail`, `drive`), with `encrypts :token`. It is not on the Gmail `EmailConnector` row: the runtime has no connector in scope, Drive has none, and several Gmail connectors would make "which row?" ambiguous.
- **The store is `GoogleOauthTokenRepository`** (persistence layer): `load`, `store` (an atomic upsert, last write wins) and `delete`. A token that can't be decrypted raises `Emails::NotConfigured`, so the mail sync skips as it did with no `token.yaml`.
- **It is injected from `config/`**: `config/initializers/emails.rb` sets `Emails::GmailAuth.token_store` inside `to_prepare`, the second case of ADR 0011's pattern (`Orchestration.prompt_resolver` is the first). A nil store is a wiring bug and raises a plain error, never `NotConfigured`.
- **`GmailAuth.forget(key)`** deletes one key through the store, so Drive setup can replace a dead token.
- **Sandboxes never get a usable token.** The copy of the dev database keeps the encrypted row, which is unreadable without `RAILS_MASTER_KEY`, and agents never receive it (sandbox ADR 0003 and 0004).

## Consequences
- The existing token is not imported: re-authorize once (Gmail, then Drive).
- After re-authorizing, restart web and jobs: a long-running process holds the old grant and writes it back on its next refresh.
- A database without the encryption key (the Docker smoke test) has no usable Google token.

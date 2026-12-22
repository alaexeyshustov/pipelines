# Connectors

This document describes the external connectors used by the application to ingest data and export results.

## Email Connectors

The application uses `Async` to concurrently fetch emails from multiple providers. Adapters are located in `lib/emails/adapters/`.

### Gmail

The Gmail connector uses the Google API to fetch and manage emails.

-   **Implementation**: `Emails::Adapters::GmailAdapter`
-   **Authentication**: OAuth 2.0
-   **Configuration**:
    -   `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`: the Google OAuth client. A blank value counts as missing (`Emails::NotConfigured`). `GMAIL_API_PROJECT_ID` is not read.
    -   The OAuth token is stored encrypted in the `google_oauth_tokens` table (see [schemas.md](schemas.md#google_oauth_tokens)), key `gmail`, shared by every Gmail connector. Google Drive uses the same client and the key `drive`. Authorize with `bin/pipeline setup --providers=gmail` (or `drive`), or Settings → Connect Gmail.
    -   Restart the web and jobs processes after re-authorizing or switching Google accounts: a long-running process still holds the old grant and writes it back on its next token refresh.
    -   The injected token store is described in [ADR 0022](adr/0022-google-oauth-tokens-in-an-encrypted-table.md).
-   **Features**:
    -   Searching messages with Gmail-specific queries.
    -   Label management (create, add, remove labels).
    -   Unread count tracking.

### Yahoo Mail

The Yahoo connector uses IMAP with App Passwords to access mailboxes.

-   **Implementation**: `Emails::Adapters::YahooAdapter`
-   **Authentication**: IMAP with App Password.
-   **Configuration**:
    -   `YAHOO_USERNAME`: Your Yahoo email address.
    -   `YAHOO_API_KEY`: An App Password generated in Yahoo Account Security settings. Both variables are required at runtime: the connector row feeds only the Settings **Test** button.
-   **Features**:
    -   IMAP-based message fetching.
    -   Flag management (mapping Yahoo-specific flags to IMAP flags).
-   **Limitation**: in the sandbox, IMAP (port 993) cannot pass the HTTP egress gateway, so Yahoo is unreachable there.

## Upgrading

From the file-based Gmail and Yahoo setup:

1. Rename `YAHOO_APP_PASSWORD` to `YAHOO_API_KEY` in `.env`. Without that, Yahoo is silently skipped.
2. Set `GMAIL_API_CLIENT_ID` and `GMAIL_API_CLIENT_SECRET`, and run `bin/rails db:migrate`.
3. Run `bin/pipeline setup --providers=gmail`, then `bin/pipeline setup --providers=drive`.
4. Delete `credentials.json`, `token.yaml` and `drive_token.yaml`, which hold plaintext refresh tokens, and remove the `*_PATH` variables from `.env`.
5. Restart the web and jobs processes after re-authorizing.

## Export Connectors

### GitHub (Gists)

The GitHub connector is used to export processed data (like the job interview tracker) to GitHub Gists.

-   **Implementation**: `GistUploader`
-   **Authentication**: Personal Access Token (PAT).
-   **Configuration**:
    -   `GITHUB_TOKEN`: Your GitHub Personal Access Token with `gist` scope.
    -   `GIST_ID`: Hex ID of an existing Gist. The web and orchestration exports use only this variable and refuse to update public gists. The CLI's `--gist_id` overrides it, and the CLI creates a new private Gist if none is set.
-   **Features**:
    -   Creating new private Gists (CLI only).
    -   Updating existing secret Gists; the ID must be hex and public gists are refused.
    -   CSV export support (via `Interviews::GistExportService`). Both entry points share `Interviews::CsvExportService`: there is no `id` column, rows are ordered by `applied_at` descending, and cells that could be read as formulas are prefixed with `'`.

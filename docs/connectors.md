# Connectors

External adapters live in `lib/emails/adapters/` (`infra`) and `app/services/gist_uploader.rb`.

## Email Connectors (`EmailConnector`)
Active "Email Ingestion" (`EmailsList`) runs providers **serially** to keep SQLite `email_sync_cursors` writes serial (only legacy `EmailsFetcher` uses `Async`).

- **Configuration hardening (`EmailConnector`):** non-deterministic `encrypts :configuration` + `:configuration` in `filter_parameters`; `ALLOWED_CONFIGURATION` allows no keys for Gmail and only `username`/`password` for Yahoo. Updating with blank password preserves the existing password; passwords are never rendered in edit forms; no `show` route. Connection-test/OAuth errors return generic flashes and log details.
- **Gmail (`Emails::Adapters::GmailAdapter`):** Google Gmail API v1 + OAuth 2.0 (client from `GMAIL_API_CLIENT_ID`/`GMAIL_API_CLIENT_SECRET`; token encrypted in `google_oauth_tokens`, key `gmail`, [ADR 0025](adr/0025-google-oauth-tokens-in-an-encrypted-table.md); restart web and jobs after re-authorizing, since a running process writes its old grant back on refresh). Web OAuth uses `POST setup` + hand-rolled `state` in `session[:gmail_oauth]` (`urlsafe_base64(32)`, `secure_compare`, deleted before checking; `WebUserAuthorizer` rejected because it pulls `Rack::Request` into `infra` and uses `!=`). CLI loopback OAuth enforces `IO.select` timeout + `state`.
- **Google Drive (`Emails::Adapters::DriveFileFetcher`):** Minimal `Net::HTTP` client for Drive v3 (`drive.readonly` token in `google_oauth_tokens`, key `drive`).
- **Yahoo Mail (`Emails::Adapters::YahooAdapter`):** Fixed `imap.mail.yahoo.com:993` in `infra` with `VERIFY_PEER` and explicit `open_timeout` (SSRF defense). Env fallback: `YAHOO_USERNAME`, `YAHOO_API_KEY` (the app password). IMAP cannot pass the sandbox's HTTP egress gateway.
  - **Text-part fetching ([ADR 0007](adr/0007-imap-adapter-seam.md)):** Never fetches `RFC822`/`BODY[]`. `ImapTextFetcher` / `ImapBodyStructure` enforce `MAX_TEXT_PART_BYTES = 1 MB`, `MAX_TEXT_PARTS = 20`, `MAX_DEPTH = 10`; multipart snippet = first 200 chars of decoded text.
  - **Attachments (`ImapAttachmentReader`):** Lists non-inline filename parts (RFC 2047/2231 decoded), verifies `UIDVALIDITY` before `list` and `data`, excludes attachments nested inside `message/rfc822`.

## GitHub Gists (`GistUploader`, `Interviews::GistExportService`)
- Env: `GITHUB_TOKEN` (`gist` scope), `GIST_ID` (hex `/\A[a-f0-9]{1,64}\z/i`; blank `""` normalized via `.presence`).
- Web/orchestration exports require `GIST_ID` (`InterviewsGistExporter` accepts/ignores legacy `gist_id` kwargs); CLI `--gist_id` overrides it and creates a new private Gist if unset.
- Update path sends `GET /gists/:id` first and refuses `public: true` before `PATCH`.
- CSV (`Interviews::CsvExportService`, shared by web and CLI): no `id` column, ordered by `applied_at DESC`, prefixes cells matching `/\A[=+\-@\t\r]/` with `'` (nil, `Date`, and header row untouched).

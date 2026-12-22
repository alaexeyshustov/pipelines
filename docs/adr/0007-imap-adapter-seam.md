# ADR 0007: IMAP adapter seam and text-part fetching

## Status
Partially superseded (original intermediate `ImapAdapter` subclass was not kept: `GmailAdapter` uses Gmail API v1 and `YahooAdapter` composes IMAP collaborators). Amended by GH #304 (text-part fetching).

## Context
Gmail and Yahoo initially duplicated IMAP search, pagination, and parsing. Later Gmail moved to `Google::Apis::GmailV1`, while Yahoo remained on `net-imap` and needed attachment/DoS hardening (GH #304: fetching `RFC822`/`BODY[]` pulled multi-MB attachments into memory).

## Decision
- **Composed IMAP collaborators:** `YahooAdapter` inherits `BaseAdapter` and composes `ImapSession`, `ImapInboxReader`, `ImapLabelManager`, `ImapTextFetcher`, `ImapBodyStructure`, `ImapBodyParser`, and `ImapAttachmentReader` rather than an intermediate `ImapAdapter` subclass.
- **No `RFC822` / `BODY[]` fetch (GH #304):** `ImapTextFetcher` uses two round trips — `BODYSTRUCTURE` + `BODY.PEEK[HEADER]`, then `BODY.PEEK[part]<0.1048576>` for text leaves only — and constructs a reduced `Mail` preserving encoded bytes plus `Content-Type`/`Content-Transfer-Encoding` from `BODYSTRUCTURE` so `ImapBodyParser`/`YahooMessageParser`/`YahooFullMessage` stay reused.

## Consequences
- `net-imap` parses `BODYSTRUCTURE` uncapped before our depth cap runs; unparseable `BODYSTRUCTURE` fails the message.
- Forwarded attachments inside `message/rfc822` parts are excluded for Yahoo (Gmail expands them); attachment bytes are fetched whole without a size cap (matching Gmail).
- `ImapSession#with_lock` is non-reentrant.

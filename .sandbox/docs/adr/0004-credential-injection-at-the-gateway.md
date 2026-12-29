---
status: accepted (verification pending)
---

# Credential injection at the egress gateway, pushed from the host

Amends [ADR 0002](0002-egress-gateway-nono-vm-firewall.md) and
[ADR 0003](0003-agent-clones-and-per-box-state.md). Operating guide:
[sandbox-network.md](../sandbox-network.md). GH #268 (phase 1 shipped in #334).

## Context

ADR 0002 left credentials in the agent: one fine-grained PAT in `GH_TOKEN`, and
OpenAI and Mistral keys that arrived through `SANDBOX_OP_ENVIRONMENT`. With no
permission prompts, a prompt injection that could read the environment could
send them to any allowed host. The gateway sees every request, so it can hold
the real values and swap them in.

The gateway must get the values without holding a long-lived 1Password
credential. The host is already signed in to 1Password, so the host reads the
Environment and pushes the three values into the running gateway.

## Decision

- **nono 0.84.0 injects the credentials.** The agent holds fixed phantoms
  (`SandboxNetwork::PHANTOMS`: `GH_TOKEN`, `OPENAI_API_KEY`, `MISTRAL_API_KEY`),
  passed by name like the proxy URL. In TLS-intercepted traffic nono replaces
  `Authorization` on requests that match a route's `endpoint_rules`. Four
  routes: `github_api` (api.github.com, `Bearer`), `github_git` (github.com,
  `basic_auth`, this repository's git paths only), `openai` and `mistral`
  (`* /v1/**`, `Bearer`). One phantom in `GH_TOKEN` covers `gh` and `git push`.
- **Agents get no 1Password value.** They hold only the three phantoms. Every
  other secret in the Environment (`RAILS_MASTER_KEY`, `YAHOO_API_KEY`,
  `GMAIL_API_*`, ...) stays on the host: `wt-init` and `wt-attach` pass none of them.
- **Fixed phantoms, no `phantom_format`.** In intercept mode nono does not check
  the phantom: any `Authorization` header, or none, gets the real value. The
  only gate is the proxy password. A `phantom_format` would derive the phantom
  from the proxy token, and a phantom that is not swapped goes upstream
  unchanged, so it would leak that token.
- **The host pushes with `sandbox-network load-credentials`.** It reads the
  Environment `SANDBOX_OP_ENVIRONMENT` (default `pipelines`) on the host with
  `op environment secret list <env> --reveal --format=json`, before it touches
  the state directory, the lock or podman. It keeps exactly one secret per
  capture name (`GH_TOKEN`, `OPENAI_API_KEY`, `MISTRAL_API_KEY`) and drops the
  rest at once. A missing or duplicated name, an empty value or one over 8 KiB
  warns, naming the secret, and is skipped. Under the lock it runs `ensure`,
  then `podman exec -i pipelines-sandbox-gateway gateway-cred-store <names>`
  with `NAME BASE64` lines on stdin and an `END <count>` trailer, then checks
  each credential with `gateway-cred-read --check` (warn only). A failing
  store exits 1 and attach stops. An empty `SANDBOX_OP_ENVIRONMENT` skips the
  read and the push, and runs `ensure` and the checks.
- **No sign-in in the helper.** (op 2.42.0 with a manually added account fails
  at once when signed out, "You are not currently signed in", checked
  2026-12-22 under a pseudo-terminal, and does not prompt; with no account
  configured at all, op asks whether to add one.) The user signs in with `eval "$(op signin)"` in
  their own shell. When `op` is signed out or missing, `load-credentials`
  exits 1 before any podman call, and `wt-init` and `wt-attach` (which call it first,
  before its registry writes) stops with the registry unchanged. `op` gets the
  caller's environment, because it needs `OP_SESSION_*`; every podman call
  drops `OP_*`, and attach unsets them after the call. op's output is parsed in
  one place and any failure raises a fixed "op returned unreadable output",
  because the json gem quotes its input in error messages.
- **The credentials live on a tmpfs in the gateway**, `/run/creds` (`mode=0700`,
  `nosuid,nodev,noexec`, `size=1m`, root-owned). The image has no `op`, `jq` or
  `unzip`, and no `USER` line: nono and `podman exec` both run as root.
  - `gateway-cred-store` (`.sandbox/gateway/cred-store.sh`) accepts only stdin
    names that are among its arguments and match `^[A-Z_][A-Z0-9_]*$`, each at
    most once, with valid base64, non-empty, at most 8 KiB. It decodes the whole
    batch into `mktemp` files inside `/run/creds` (mode 600) and renames them
    into place only when every line is good, so a failure changes nothing. It
    refuses a directory that is missing, a symlink or not mode 700, and a batch
    whose `END <count>` trailer is missing or wrong, so a truncated stream
    stores nothing. It stops reading at a valid trailer and does not depend on
    EOF, which `podman exec -i` may not pass on. It refuses a decoded value
    containing CR, LF or NUL, naming only the secret. A name absent from a push keeps its value; nothing is ever
    deleted. It runs on bash 3.2 with BSD tools in the tests and bash 5.2 with
    GNU tools in the gateway.
  - `gateway-cred-read` (`.sandbox/gateway/cred-read.sh`) is nono's capture
    command: `[--check] [--prefix P] [--basic USER] NAME`. It prints the file
    with the `printf` builtin, checks `NAME` before any read, prints nothing on
    failure and never a value on stderr. A missing file says "NAME is not
    loaded; run sandbox-network load-credentials".
- **`cmd://` capture, TTL 30 s, timeout 5 s.** Each credential is
  `credential_key: "cmd://<name>"` with a `credential_capture.<name>` command
  `gateway-cred-read … <NAME>`, `timeout_secs` 5 and `cache_ttl_secs` 30. A read
  is a local file read, and 30 s bounds how long a push takes to reach nono.
  `file://` and keystore keys are loaded at nono's startup, so they cannot
  follow a push. The repository holds only secret names.
- **nono does not cache a failed capture** (checked on 0.84.0 by
  `NonoFailedCaptureTest`): a request before the value exists gets 503
  `managed_credential_unavailable`, and the first request after the push
  succeeds. No restart loop is needed.
- **Every route host is paired with an `allow_domain` object** whose endpoints
  contain the route's rules. Route rules decide where the credential is
  injected; the allow entry decides what is reachable; anything else gets a
  logged 403 (`denial_category=endpoint_policy`). `api.openai.com` and
  `api.mistral.ai` moved from tunnelled strings to `* /v1/**`; `api.github.com`
  gained `GET /user` for `gh api user`.
- **`ensure` and `run-agent` warn after they create, start or replace the
  gateway**: "the gateway holds no credentials; run sandbox-network
  load-credentials (or wt-init or wt-attach)". `ensure` never reads a credential. It
  also warns while a leftover `gh-token` exists.
- **Refusals.** `run-agent CONTAINER [PODMAN_ARGS] -- IMAGE [CMD]` scans only
  what comes before the first `--`, which it passes to podman; with no `--` it
  scans everything (fail closed). An unlisted flag just before `--` is refused
  with a `--flag=value` hint, because pflag would take `--` as its value. It
  refuses caller `--env`/`-e` for a phantom name, `OP_*`, `RAILS_MASTER_KEY`,
  `SECRET_KEY_BASE` or a name containing `*`, in any spelling (`--env`, `-e`,
  pflag clusters such as `-ie NAME` or `-eNAME`), any name that is not a whole
  identifier, a newline in a name or a `--secret` value, plus `--env-host`,
  `--env-file`, `--env-merge` and `--secret` with `type=env`. It unsets `OP_*`,
  `RAILS_MASTER_KEY` and `SECRET_KEY_BASE` in the environment it hands to
  `podman`. The agent never gets 1Password access: no `OP_*`, no `op`, and no
  1Password host in the allowlist.
- **nono 0.84.0** replaces 0.82.0 (gateway pin and host). 0.83 normalizes
  endpoint paths and keeps command-only route hosts out of the session
  allowlist, which is why the `allow_domain` pairing is needed.

## Rejected

- **A service account in the gateway:** a long-lived 1Password credential in the
  VM, read access to the whole Environment, rate limits, and `op` and `jq` in
  the image.
- **A 1Password session in the gateway:** it expires after 30 minutes idle and
  is tied to the host's op configuration.
- **The app's `.env` pipe:** there is no 1Password desktop app on the host.
- **`file://` and keystore credential keys:** they are loaded at nono's startup.
- **attach signing in:** the user's shell owns the session.
- `op://` credential keys: read once at startup.
- A dedicated vault of three items: a second place to maintain, where the
  Environment already exists.
- `phantom_format`: derived from the proxy token and unchecked in intercept mode.
- Reverse-proxy base URLs: every client would need its base URL changed.
- mitmproxy: nono already intercepts and enforces the endpoint rules.

## Consequences

- A started or recreated gateway has no credentials until the next push, so
  requests that need one get 503 (`managed_credential_unavailable`, fails closed
  per request). `podman restart` empties them too.
- A 1Password outage does not affect running sessions: the gateway keeps what it
  was pushed.
- Every attach needs `op` signed in on the host.
- A sandbox's dev server cannot decrypt `email_connectors` (and the other
  encrypted columns): agents never get `RAILS_MASTER_KEY`. The test environment
  uses fixed keys, so specs in boxes are unaffected.
- Boxes no longer get `GMAIL_API_*`, `YAHOO_API_KEY` or any other Environment
  secret.
- The agent can still *use* the credentials on mapped endpoints.
- The read sits outside the lock, so two concurrent pushes can land out of order
  and leave a stale value until the next push.

## Limitations

- A phantom sent to another allowed host (rubygems, Anthropic, github.com paths
  without credentials) is forwarded unchanged. It is worthless there; nono
  cannot refuse by header content.
- `RAILS_MASTER_KEY`: agents never receive it, so the copied database's encrypted
  columns stay ciphertext (ADR 0003). If agents ever get the key, the copy needs
  scrubbing again (one was built and dropped in PR #434).
- nono can read `/run/creds`: it runs as the same uid. The files are hygiene and
  rotation, not isolation from nono.
- nono's audit log records the capture argv and stderr, which carry names only.
- The profile's Claude OAuth token is mounted read-only into every box, by
  design. It does not come from the Environment.

## Migration

Every running box holds the real PAT, and boxes started with
`SANDBOX_OP_ENVIRONMENT` hold the real OpenAI and Mistral keys, the Yahoo app
password, the Gmail OAuth client secret and `RAILS_MASTER_KEY`. The new launch
config replaces each box on its next attach, but a box nobody re-attaches keeps
the real values, and replaced boxes keep home volumes that may hold them in
transcripts.

1. Put a **new** fine-grained PAT and **new** test-scoped OpenAI and Mistral
   keys into `pipelines` as `GH_TOKEN`, `OPENAI_API_KEY` and `MISTRAL_API_KEY`.
2. Revoke the old PAT and the old OpenAI and Mistral keys.
3. Delete `~/.config/pipelines-sandbox/gh-token`.
4. Delete the Anthropic API key secret from `pipelines`: the app no longer reads it.
5. Rotate the secrets boxes used to hold (R7): a new Yahoo app password into
   `YAHOO_API_KEY` and a new Gmail OAuth client secret into
   `GMAIL_API_CLIENT_SECRET`, then revoke the old ones. `RAILS_MASTER_KEY` is
   kept, because rotating it means re-encrypting the credentials file and the
   encrypted rows.
6. `wt-recreate` every box that ran with `SANDBOX_OP_ENVIRONMENT`. Its home
   volume and clone may hold old values, `RAILS_MASTER_KEY` included, in
   transcripts or files. Running `wt-init` is enough for the other boxes: it warns about a running box with a stale launch config and never replaces it; `wt-recreate` does.

## Rotation

Change the value in `pipelines`, then run `sandbox-network load-credentials` or
attach any box. The new value reaches every agent within 30 s (the capture's
TTL) and replaces no agent. `podman restart` of the gateway empties the
credentials until the next push.

## Verification

**To do. Nothing below has been run.** Record the date and versions when done.

Integration, on the rootful machine, with nono 0.84.0 on the host, after
`eval "$(op signin)"`:
`ruby .sandbox/test/integration/sandbox_network_integration.rb <agent-image>`.

Gateway smoke run, read-only filesystem, `--cap-drop ALL`:

- `podman build .sandbox/gateway` succeeds and `command -v op jq` finds nothing
  in the image;
- a dummy value pushed with `podman exec -i … gateway-cred-store` reads back with
  `gateway-cred-read`;
- one real credentialed request through nono returns 200.

Manual, in a real `wt-attach` session:

- `git push` of a scratch branch and `gh pr create --draft`, then close the PR
  and delete the branch;
- `bundle install`, `pnpm install` and `rbs collection install` through the 0.84
  gateway;
- a streaming `ruby_llm` request to OpenAI or Mistral;
- attach with `op` signed out fails and touches nothing;
- rotation through `load-credentials`, with the agents' container `Id`s unchanged;
- a gateway restart gives 503 until the next push;
- GitHub accepts `Bearer` with a fine-grained PAT on REST and GraphQL, and Basic
  `x-access-token:<PAT>` on git smart HTTP (unverified until now);
- carry out the Migration on this machine, then confirm that `ensure` no longer
  warns about `gh-token`.

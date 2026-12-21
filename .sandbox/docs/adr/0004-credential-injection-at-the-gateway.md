---
status: accepted (verification pending)
---

# Credential injection at the egress gateway, from 1Password

Amends [ADR 0002](0002-egress-gateway-nono-vm-firewall.md) and
[ADR 0003](0003-agent-clones-and-per-box-state.md). Operating guide:
[sandbox-network.md](../sandbox-network.md). GH #268 (phase 1 shipped in #334).

## Context

ADR 0002 left credentials in the agent: one fine-grained PAT in `GH_TOKEN`, and
OpenAI and Mistral keys that arrived through `SANDBOX_OP_ENVIRONMENT`. With no
permission prompts, a prompt injection that could read the environment could
send them to any allowed host. The gateway sees every request, so it can hold
the real values and swap them in.

## Decision

- **nono 0.84.0 injects the credentials.** The agent holds fixed phantoms
  (`SandboxNetwork::PHANTOMS`: `GH_TOKEN`, `OPENAI_API_KEY`, `MISTRAL_API_KEY`),
  passed by name like the proxy URL. In TLS-intercepted traffic nono replaces
  `Authorization` on requests that match a route's `endpoint_rules`. Four
  routes: `github_api` (api.github.com, `Bearer`), `github_git` (github.com,
  `basic_auth`, this repository's git paths only), `openai` and `mistral`
  (`* /v1/**`, `Bearer`). One phantom in `GH_TOKEN` covers `gh` and `git push`.
- **Fixed phantoms, no `phantom_format`.** In intercept mode nono does not check
  the phantom: any `Authorization` header, or none, gets the real value. The
  only gate is the proxy password. A `phantom_format` would derive the phantom
  from the proxy token, and a phantom that is not swapped goes upstream
  unchanged, so it would leak that token.
- **`cmd://` capture, not `op://` keys.** Each credential is
  `credential_key: "cmd://<name>"` with a `credential_capture.<name>` command
  `gateway-op-read … op://pipelines-sandbox-agent/<item>/<field>`, `timeout_secs`
  15 and `cache_ttl_secs` 900. nono runs it lazily and caches per host for the
  TTL, so a rotated secret takes effect within 15 minutes with no restart.
  `op://` keys are read once at startup and need the service-account token in
  nono's environment. The repository holds only `op://` references.
- **The wrapper** (`.sandbox/gateway/op-read.sh`, installed as
  `/usr/local/bin/gateway-op-read`) reads the token from
  `/run/gateway/op-token`, puts it only in `op`'s environment, sets
  `OP_CACHE=false` and a private `OP_CONFIG_DIR` under `/tmp`, unsets
  `NONO_PROXY_PASS` and formats values with the `printf` builtin. `--prefix`
  refuses a value without it (`github_pat_`: classic tokens cannot be limited to
  one repository), `--basic USER` prints `USER:<value>` for git, and `--check`
  validates without printing. `entrypoint.sh` never exports the token.
- **Every route host is paired with an `allow_domain` object** whose endpoints
  contain the route's rules. Route rules decide where the credential is
  injected; the allow entry decides what is reachable; anything else gets a
  logged 403 (`denial_category=endpoint_policy`). `api.openai.com` and
  `api.mistral.ai` moved from tunnelled strings to `* /v1/**`; `api.github.com`
  gained `GET /user` for `gh api user`.
- **The service-account token** lives in `~/.config/pipelines-sandbox/op-token`
  (mode 600, `ops_` prefix), mounted read-only at `/run/gateway/op-token`.
  `ensure` requires it and it replaces `gh-token` entirely. It is in the
  **gateway** fingerprint only: a single-file bind mount pins the file's inode,
  so a token replaced by rename would not reach a running gateway; with it in
  the fingerprint the next `ensure` recreates only the gateway.
- **`ensure` checks every credential** after it creates or starts the gateway
  (`podman exec … timeout 15 gateway-op-read --check …`, once per capture entry,
  after the firewall is applied) and only warns on failure, so a 1Password outage does not block hosts that need no
  credential. It also warns while a leftover `gh-token` exists.
- **Refusals.** `run-agent` refuses caller `--env`/`-e` for a phantom name or
  `OP_*` or a name containing `*`, in any spelling (`--env`, `-e`, pflag clusters
  such as `-ie NAME` or `-eNAME`), plus `--env-host`, `--env-file`, `--env-merge`
  and `--secret` with `type=env`, and unsets `OP_*` in the
  environment it hands to `podman`. `attach-worktree` refuses Environment
  secrets named `OPENAI_API_KEY`, `MISTRAL_API_KEY` or `OP_*`, before the image
  build. The agent never gets 1Password access: no `OP_*`, no `op`, and no
  1Password host in the allowlist.
- **Stay on `SANDBOX_OP_ENVIRONMENT`:** `YAHOO_APP_PASSWORD` (IMAP, not HTTP),
  `ANTHROPIC_API_KEY` (api.anthropic.com also carries Claude Code's own OAuth
  traffic, so a route would apply to it), `GEMINI_API_KEY` (host not allowed)
  and the gists `GITHUB_TOKEN` (`/gists` is not allowed).
- **nono 0.84.0** replaces 0.82.0 (gateway pin and host). 0.83 normalizes
  endpoint paths and keeps command-only route hosts out of the session
  allowlist, which is why the `allow_domain` pairing is needed.

## Rejected

- `op://` credential keys: read once at startup, and they put the token in
  nono's environment.
- `phantom_format`: derived from the proxy token and unchecked in intercept mode.
- Reverse-proxy base URLs: every client would need its base URL changed.
- mitmproxy: nono already intercepts and enforces the endpoint rules.

## Consequences

- A 1Password outage means 503 on GitHub and the model APIs (fails closed per
  request, `managed_credential_unavailable`).
- One `op read` per credential host per TTL: about 4 per 15 minutes. Check
  `op service-account ratelimit` once the account exists.
- The agent can still *use* the credentials on mapped endpoints. The service
  account is read-only and scoped to one vault of test keys.

## Limitations

- A phantom sent to another allowed host (rubygems, Anthropic, github.com paths
  without credentials) is forwarded unchanged. It is worthless there; nono
  cannot refuse by header content.
- The Anthropic key is still a leak path through `SANDBOX_OP_ENVIRONMENT`.
- The wrapper keeps the service-account token out of nono's *environment*, not
  out of its reach: nono runs as the same uid and can read the 600 mount. That
  is hygiene and rotation, not isolation.

## Migration

Every running box holds the real PAT, and boxes started with
`SANDBOX_OP_ENVIRONMENT` hold the real OpenAI and Mistral keys. The new phantom
names change the agent fingerprint, so each box is replaced on its next attach,
but a box nobody re-attaches keeps the real values, and replaced boxes keep home
volumes that may hold them in transcripts.

0. Before any `ensure` or attach: create the vault `pipelines-sandbox-agent`
   with its items and the read-only service account, and save the token to
   `~/.config/pipelines-sandbox/op-token` (mode 600, `ops_` prefix). Without it
   `ensure` fails with "token not found".
1. Create **new** test-scoped keys in the vault.
2. Revoke the old PAT and the old OpenAI and Mistral keys.
3. Delete `~/.config/pipelines-sandbox/gh-token`.
4. Remove `OPENAI_API_KEY` and `MISTRAL_API_KEY` from the Environment; attach
   refuses them afterwards.
5. Attach or `recreate-worktree` every box.

## Rotation

The service-account token is created with `--expires-in 90d`. The credential
check runs only when `ensure` creates or starts the gateway, so after expiry a
running gateway just returns 503s with no warning. Rotate before expiry.
Replacing `op-token` by rename changes the gateway fingerprint, so the next
`ensure` recreates the gateway; agents are left alone.
## Verification

**To do. Nothing below has been run.** It needs the real vault and service
account, which do not exist yet. Record the date and versions when done.

Integration, on the rootful machine, with nono 0.84.0 on the host:
`ruby .sandbox/test/integration/sandbox_network_integration.rb <agent-image>`
(the 11 GH #268 checks and the existing 15, including that a github.com path
outside the credential route gets 401, i.e. no credential).

Gateway smoke run, read-only filesystem, `--cap-drop ALL`, token mounted:

- `gateway-op-read op://…` works with the real service account (config under
  `/tmp`, 1Password reachable from the default network, token starts with `ops_`);
- one real credentialed request through nono returns 200, and
  `podman top pipelines-sandbox-gateway` shows no `op` process afterwards.

Manual, in a real `attach-worktree` session:

- `git push` of a scratch branch and `gh pr create --draft`, then close the PR
  and delete the branch;
- `bundle install`, `pnpm install` and `rbs collection install` through the 0.84
  gateway;
- a streaming `ruby_llm` request;
- rotate a secret in 1Password: the new value works within the TTL (or right
  after `podman restart`), and the agent's container `Id` is unchanged;
- replace the service-account token file by rename: the next `ensure` recreates
  the gateway, the agents' `Id`s are unchanged and credentialed requests return 200;
- the service account is read-only: a write such as `op item create` in the
  vault is refused (or record that it holds only the `read_items` grant);
- GitHub accepts `Bearer` with a fine-grained PAT on REST and GraphQL, and Basic
  `x-access-token:<PAT>` on git smart HTTP (unverified until now);
- carry out the Migration on this machine, then confirm that `ensure` no longer warns.

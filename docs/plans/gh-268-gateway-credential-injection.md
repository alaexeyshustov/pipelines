# Plan: inject sandbox credentials at the egress gateway, from 1Password (GH #268)

**Status:** planned | **Branch:** `feat/gh-268-inject-sandbox-credentials-at-the-egress-gateway` | One PR | Spec: issue body (Phase 2 only; Phase 1 shipped in #334)

No Archspec layer applies. `Archspec.rb` scans only `app/` and `lib/`, and `.rubocop.yml` excludes `.sandbox/**/*`. There is no Gemfile, config or model change, so `archspec reflect` isn't needed.

## Answers to the issue's open questions

Verified with a loopback experiment: `nono proxy` against local HTTP and HTTPS echo upstreams, with a stub `op` that logs every call. First run on 0.82.0 (2026-12-19). The checks the decisions rest on were re-run on **0.84.0** (2026-12-21) with the same results: injection on intercepted traffic, the phantom left unchecked, 403 on an unlisted path, 407 without proxy auth, the `basic_auth` encoding, and `cmd://` TTL rotation.

**1. Where standalone `nono proxy` injects, and what the phantom is.**
- **Where it injects:**
  - In TLS-intercepted CONNECT traffic, when host:port matches a `custom_credentials.upstream` whose name is in `network.credentials` and the request matches that route's `endpoint_rules`. The log shows `TLS interception active for N route(s)` and `tls_intercept: selected route '<name>'`, and the upstream receives `Bearer <real>`.
  - In reverse-proxy routes, `http://<proxy>/<service>/…`.
  - Plain-HTTP absolute-form forward requests get no injection. Without interception, a CONNECT to a route upstream is blocked ("use reverse proxy path instead").
- **The phantom isn't checked in intercept mode.** A wrong phantom, the bare proxy token, the `token` scheme and no `Authorization` header at all each get the real value. The only gate is `Proxy-Authorization`: without it the proxy answers 407, logged `denial_category=authentication_failed`.
- **Reverse routes do check it.** They accept only `phantom_format` (the schema field; not `phantom_template`) with `{}` replaced by the session token, which is `NONO_PROXY_PASS`.
- **Does deriving the phantom from the proxy token matter?** Not inside the sandbox: agents already hold the proxy token, and that alone triggers injection. It matters outside: a phantom that isn't swapped goes upstream unchanged, so a token-derived phantom would leak the proxy token. → Use a fixed phantom.
- **How the mapping is enforced** (verified at an explicit port, `localhost:18443`):
  - A request outside the route's rules is logged as "forwarding without credentials" and passes upstream with the client's own header.
  - If the same host:port is also an `allow_domain` object, its endpoints are merged into the route. The banner's `endpoint_rules: N` becomes route plus allow rules.
  - Paths listed only in `allow_domain` go through route `_ep_<host>`, without credentials.
  - Anything else gets **403**, logged `proxy request denied … denial_category=endpoint_policy`.
  - **Unverified:** the same pairing at the default port (`api.github.com` ↔ `https://api.github.com`). Step 1 checks it from the banner, offline.

**2. How nono resolves `op://`.**
- It runs `op read -- op://v/i/f` with nono's own environment, so it uses `OP_SERVICE_ACCOUNT_TOKEN` from there. The binary contains "1Password CLI ('op') not found", so **the gateway image needs `op`**.
- It reads **once per route at startup**: 2 routes gave 2 calls, and requests caused none. A value changed afterwards was never picked up.
- If the read fails, the proxy still starts. The route shows `✗ (credential_unavailable)` and requests get 503, but the `/dev/tcp` readiness probe still passes.
- `cmd://<name>` with a top-level `credential_capture.<name>` behaves differently:
  - The command runs lazily on first use, and the result is cached per host for `cache_ttl_secs` (default 900, max 3600), then re-run. With a 3 s TTL, v1 became v2 with no restart.
  - A trailing newline is trimmed.
  - It fails closed per request: 503 `credential_capture_failed`, logged `managed_credential_unavailable`.
  - A missing executable only causes a startup warning.
  - `nono profile validate` and `nono why` work on the host without the executable.

**3. Can one phantom in `GH_TOKEN` cover both `gh` and `git push`?** Yes.
- Two routes, a header route on api.github.com and `basic_auth` on github.com, can share `env_var: GH_TOKEN`. The only rule nono enforces is that routes sharing an env var have the same `phantom_format`.
- The header is overwritten, and injected even when the client sends none, so git needs no credential helper.
- **Caveat:** `basic_auth` sends `Basic base64(<secret>)` verbatim, with no username, so the secret must already be `user:token`.
- **Unverified:** that GitHub accepts Bearer with a fine-grained PAT on REST/GraphQL, and Basic `x-access-token:<PAT>` on git smart HTTP. Step 5 checks both.

**4. TTL or gateway recreate?** A TTL, through `cmd://` capture: rotation takes effect within the TTL, and agents and the gateway keep running.

**5. Which `SANDBOX_OP_ENVIRONMENT` secrets move?**
- **Move:** `GH_TOKEN` (today from `gh-token`), `OPENAI_API_KEY` and `MISTRAL_API_KEY` (`config/initializers/ruby_llm.rb`). All Bearer.
- **Stay:**
  - `YAHOO_APP_PASSWORD`: IMAP, not HTTP.
  - `ANTHROPIC_API_KEY`: api.anthropic.com also carries Claude Code's own OAuth traffic, so an `x-api-key` route would apply to it too.
  - `GEMINI_API_KEY`: the host isn't allowed.
  - `GITHUB_TOKEN` for gists: `/gists` isn't allowed.
- `SANDBOX_OP_ENVIRONMENT` stays for everything that isn't injected, and refuses the injected names.

## Decisions

- **User's calls (2026-12-21):**
  - **Vault and items:** vault `pipelines-sandbox-agent`; `op://pipelines-sandbox-agent/github/token`, `op://pipelines-sandbox-agent/openai/credential`, `op://pipelines-sandbox-agent/mistral/credential`. Test-scoped keys only. The user creates them.
  - **Anthropic stays** on `SANDBOX_OP_ENVIRONMENT`, recorded as a known leak path in ADR 0004.
  - **Acceptance criterion 3 is softened.** nono refuses unlisted hosts and endpoints outside the mapping on credential hosts, but a phantom sent to another allowed host (rubygems, Anthropic, github.com paths without credentials) is forwarded unchanged. It's worthless there. nono has no way to refuse by header content. Recorded in ADR 0004.
  - **TTL 900 s** (rotation within 15 min, about 4 `op read` calls per 15 min per host). Check `op service-account ratelimit` once the account exists.
  - **Upgrade nono to 0.84.0** in this PR (gateway pin and host).
- **`cmd://` capture, not `op://` keys.** Each credential is `credential_key: "cmd://<name>"`, with `credential_capture.<name>.command = ["/usr/local/bin/gateway-op-read", …, "op://<vault>/<item>/<field>"]`, `timeout_secs: 30` and `cache_ttl_secs: 900`. The repo still holds only `op://` references.
  - Why: it gives rotation without restarts, keeps the service-account token out of nono's environment, lets the wrapper build `x-access-token:<PAT>` from one field, and keeps the `github_pat_` check.
- **Capture wrapper** `.sandbox/gateway/op-read.sh`, installed as `/usr/local/bin/gateway-op-read [--prefix P] [--basic USER] op://…`:
  - It reads the token from `${GATEWAY_OP_TOKEN_FILE:-/run/gateway/op-token}`, sets it only in `op`'s environment, and runs `op read --no-newline -- <uri>`.
  - With `--prefix`, a value without that prefix is refused (exit 1, nothing printed). This moves `read_pat!`'s `github_pat_` check to request time.
  - `entrypoint.sh` doesn't export `OP_SERVICE_ACCOUNT_TOKEN`.
- **Fixed phantoms set by run-agent, and no `phantom_format`:** `PHANTOMS = { "GH_TOKEN" => "github_pat_sandbox_phantom", "OPENAI_API_KEY" => "sk-sandbox-phantom", "MISTRAL_API_KEY" => "sandbox-phantom" }` in `sandbox_network.rb`.
  - They're passed by name, as today. A test ties the keys to the policy's `env_var` set.
  - Phantom names are in `agent_args`, so adding a credential replaces agents. Endpoint edits don't.
- **Every route host has a matching `allow_domain` object**, and the route's `endpoint_rules` are a subset of its endpoints. Route rules decide where the credential is injected; the allow entry decides what is reachable at all; anything else gets a logged 403.
  - `api.openai.com` and `api.mistral.ai` change from tunnelled strings to `* /v1/**` in both places.
  - `api.github.com` gains `GET /user`, needed for `gh api user`.
  - Routes:
    - `github_api`: `https://api.github.com`, `Bearer {}`, all api.github.com endpoints.
    - `github_git`: `https://github.com`, `basic_auth`, this repo's git smart-HTTP paths only: `* /alaexeyshustov/pipelines.git/**`, `GET …/pipelines/info/refs`, `POST …/pipelines/git-upload-pack` and `POST …/pipelines/git-receive-pack`.
    - `openai` and `mistral`: `Bearer {}`, `* /v1/**`.
    - rubysec and gem_rbs_collection stay reachable but get no credentials.
  - Verified shape (one route):
    ```json
    "custom_credentials": { "github_git": { "upstream": "https://github.com", "credential_key": "cmd://github_git",
      "env_var": "GH_TOKEN", "inject_mode": "basic_auth", "endpoint_rules": [ … ] } },
    "credential_capture": { "github_git": { "command": ["/usr/local/bin/gateway-op-read", "--prefix", "github_pat_",
      "--basic", "x-access-token", "op://pipelines-sandbox-agent/github/token"], "timeout_secs": 30, "cache_ttl_secs": 900 } }
    ```
- **Service-account token:**
  - It lives in `~/.config/pipelines-sandbox/op-token`, mode 600, must start with `ops_`, and is mounted read-only at `/run/gateway/op-token`.
  - `ensure` requires it. It replaces `gh-token` entirely: no dual mode, so a 1Password outage means 503 on GitHub and the model APIs.
  - It isn't in either fingerprint, because it's read on every capture, so replacing it needs no restart.
- **run-agent refuses** caller `--env`/`-e` for a `PHANTOMS` name or anything starting with `OP_`, plus `--env-host` and `--env-file`. It also unsets `OP_*` in the environment it hands to `podman`.
- **attach-worktree** refuses Environment secrets named `OPENAI_API_KEY`, `MISTRAL_API_KEY` or `OP_*`, before the image build.
- **A new ADR 0004** records the decision. ADR 0002's Limitations and its PAT bullet are amended.

## Steps

### 1. Gateway: nono 0.84, `op`, capture wrapper, credential policy (red first)

**Files** (no Archspec layer):
- `.sandbox/gateway/Containerfile`:
  - `NONO_VERSION=0.84.0`, `NONO_SHA256_ARM64=537361bf7d6d442e393f7879c7dd0867a451141a0f7523857c5da068fe7a5d11`, `NONO_SHA256_AMD64=2d113ca50d83caf8c8ce3e04a7cc563c5a7e27056f591eaf44dc0d555baf7b85` (from the release's `SHA256SUMS.txt`, checked 2026-12-21).
  - `ARG OP_VERSION` (the host has 2.42.0), `OP_SHA256_ARM64`/`OP_SHA256_AMD64`, `unzip`, the zip from `cache.agilebits.com`, `sha256sum --check`, `op --version`.
  - A COPY of `op-read.sh` to `/usr/local/bin/gateway-op-read` with mode 0755.
- `.sandbox/gateway/op-read.sh` (new).
- `.sandbox/gateway/policy.json`.
- `.sandbox/test/support/op`: add a `read --no-newline -- <uri>` mode, driven by `STUB_OP_ITEMS` JSON, with `STUB_OP_LOG` recording argv and whether `OP_SERVICE_ACCOUNT_TOKEN` was set.
- Host: `brew upgrade nono` to 0.84.0. The version-gated tests below skip on any other version.

**nono 0.83/0.84 changes to watch:**
- 0.83 normalizes endpoint rule paths (breaking, nolabs-ai/nono#2300).
- 0.83 keeps command-only route hosts out of the session allowlist (#2363). This is why the `allow_domain` pairing is needed.
- 0.83 allows ambiguous paths for catch-all endpoint rules (#2379). npm stays tunnelled in this PR anyway.
- 0.84 makes provider network narrowing explicit (#2448).

The existing policy's rules must behave the same: the current `GatewaySourceTest` cases and the step 5 integration run cover this.

**Red** (`.sandbox/test/sandbox_network_test.rb`, `GatewaySourceTest` plus a new `GatewayCredentialTest`):
- `network.credentials` equals the `custom_credentials` keys, which are `github_api`, `github_git`, `openai` and `mistral`.
- Every `credential_key` is `cmd://<name>` with a matching capture entry.
- Every capture command is `[/usr/local/bin/gateway-op-read, …, "op://pipelines-sandbox-agent/…"]` with TTL 900 and timeout 30.
- No `phantom_format`, and no `op://` used directly as `credential_key`.
- Pairing: each route host has an `allow_domain` object, and the route rules are a subset of its endpoints.
- The domain set is unchanged.
- `test_github_api_is_limited_to_this_repository_and_graphql` now also expects `/user`.
- OpenAI and Mistral allow only `* /v1/**`.
- `github_git` rules are exactly the 4 git paths listed above.
- When the host's nono equals the Containerfile's `NONO_VERSION` (skip otherwise):
  - `nono profile validate` passes;
  - `nono why` allows `https://api.github.com/user`;
  - `nono proxy --port 0 --profile policy.json`, with a temp HOME and `NONO_NO_UPDATE_CHECK=1`, prints one banner line per route with `intercept: on` and `endpoint_rules:` equal to route plus allow counts. This proves the pairing at the default port. It needs no network, because `cmd://` keys don't resolve at startup.
- Containerfile: `NONO_VERSION=0.84.0`, the op version ARG, four 64-hex checksums, `unzip`, `op --version`, and the wrapper COPY.
- `op-read.sh`, run against the stub `op` with `GATEWAY_OP_TOKEN_FILE` pointing at a temp 600 file:
  - passes `bash -n`;
  - prints the value with no newline;
  - with `--basic x-access-token` prints `x-access-token:<v>`;
  - with `--prefix github_pat_` and a `ghp_x` value: exit 1, empty stdout;
  - with no token file: exit 1;
  - the argv `op` receives is exactly `read --no-newline -- op://…`;
  - the token never appears in stdout or stderr.
- `entrypoint.sh` doesn't mention `OP_SERVICE_ACCOUNT_TOKEN`.

**Acceptance:**
- `podman build .sandbox/gateway` succeeds, and the image's `nono --version` prints 0.84.0.
- `podman run --rm --entrypoint op <img> --version` prints `OP_VERSION`.
- A smoke run in the gateway (read-only filesystem, `--cap-drop ALL`, token mounted) can run `gateway-op-read op://…` with the real service account. This confirms that `op` works with HOME under `/tmp` and reaches 1Password from the default network, and that the token starts with `ops_`.

### 2. Helper: op-token, phantoms, refusals (red first)

**Files:**
- `.sandbox/bin/sandbox_network.rb`:
  - `read_op_token!` replaces `read_pat!` (around lines 197, 422 and 472);
  - `gateway_run_args` gains the op-token mount;
  - `agent_args` passes each `PHANTOMS` name instead of `GH_TOKEN` (around line 235);
  - `run_agent` merges `PHANTOMS` instead of the PAT (around line 476), refuses the flags listed above and scrubs `OP_*`.
- `.sandbox/test/sandbox_fixtures.rb`: `install` writes `op-token` = `ops_test` (600) and no `gh-token`.
- `.sandbox/test/sandbox_network_test.rb`, including the contract comment.

**Red:**
- `read_op_token!` accepts `ops_…`. It refuses mode 644, a missing file (the message names `op-token` and `sandbox-network.md`) and a value without the `ops_` prefix.
- `agent_args`:
  - has `--env` for all three names;
  - never contains a phantom value, `op-token` or `OP_`.
- `gateway_run_args` has `src=…/op-token,dst=/run/gateway/op-token,ro`.
- The policy's `env_var` set equals `PHANTOMS.keys`.
- CLI:
  - `ensure` with a missing, 644 or non-`ops_` token exits 1 with no `run`.
  - An absent gateway's `run --detach` mounts the token.
  - `run-agent`: the env log has every phantom value and no `OP_*`, even when the caller sets `OP_SERVICE_ACCOUNT_TOKEN`.
  - `--env OPENAI_API_KEY`, `-e GH_TOKEN=x`, `--env OP_SERVICE_ACCOUNT_TOKEN`, `--env-host` and `--env-file=f` are each refused with no `run`.
- Rewrite the read_pat and PAT tests (`test_read_pat_*`, `…_not_a_fine_grained_pat`, `…_bad_token_before_creating_anything`, `…_secrets_only_through_the_environment`, `…_agent_args_and_the_proxy_environment`) for the op-token and phantoms.

**Acceptance:** the file is green, and `git grep -n 'gh-token\|read_pat' .sandbox/bin/sandbox_network.rb` is empty.

### 3. attach-worktree, recreate-worktree, session bootstrap (red first)

**Files:**
- `.sandbox/bin/attach-worktree`:
  - the usage text names `op-token` instead of `gh-token`, with the rotation note;
  - the comment around lines 160–166;
  - the host-tools regex (around line 185) gains an `OP_` prefix rule ("would give the agent 1Password access");
  - the egress-override regex (around line 189) gains `OPENAI_API_KEY` and `MISTRAL_API_KEY`.
- `.sandbox/bin/recreate-worktree`: the help text (around line 25) says rotation needs no recreate.
- `.sandbox/profiles/lib/session-common.sh`: comment only (`GH_TOKEN` is a phantom).
- `.sandbox/test/db_helper_test.rb`.

**Red:**
- The egress-override test list (around line 753) gains the two new names.
- `OP_SERVICE_ACCOUNT_TOKEN` in the Environment is refused with no run.
- `test_attach_launches_through_the_gateway`: all three phantoms are present, and the run line has no `OP_`.
- In the prerequisites test, "classic/missing GitHub token" becomes "op-token not `ops_`/missing".
- A leftover `gh-token` holding `github_pat_real` never reaches the env log.
- A static test (next to the apt test) checks that no `.sandbox/profiles/*/Containerfile` matches `agilebits|1password`.
- `session_common_test.rb` stays green.

**Acceptance:** the full `.sandbox` loop is green from the primary checkout, and `git grep -n gh-token .sandbox/bin` is empty.

### 4. Docs and ADR

**Files:**
- New `.sandbox/docs/adr/0004-credential-injection-at-the-gateway.md`:
  - **Context:** ADR 0002's Limitations.
  - **Decision:** the decisions above, including the nono 0.84 upgrade.
  - **Rejected:**
    - `op://` keys: read only at startup, and they put the token in nono's environment;
    - `phantom_format`: derived from the proxy token and unchecked in intercept mode;
    - reverse-proxy base URLs: every client would need its base URL changed;
    - mitmproxy.
  - **Consequences:**
    - 503 on a 1Password outage;
    - one `op read` per host per TTL;
    - the agent can still *use* credentials on mapped endpoints.
  - **Limitations:**
    - a phantom sent to another allowed host goes upstream unchanged (worthless there);
    - the Anthropic key is still a leak path.
  - **Verification:** filled in at step 5.
- `0002-egress-gateway-nono-vm-firewall.md`: status "amended by 0003, 0004"; the PAT bullet and the first Limitations bullet point to 0004; the nono version in Verification is superseded by 0004's.
- `0001-podman-sandbox-for-github-issues.md`: the `gh-token` line (around line 91).
- `.sandbox/docs/sandbox-network.md`:
  - the state-dir listing;
  - a "Credentials" section: the vault and items, `op service-account create <name> --vault pipelines-sandbox-agent:read_items --expires-in …` (check the syntax with `--help`), saving the token with mode 600, and the PAT scopes table;
  - "Adding a credential": `credentials`, `custom_credentials`, `credential_capture`, the paired `allow_domain`, `PHANTOMS`, the attach regex and `nono profile validate`;
  - "Rotation": takes effect within 15 min, or immediately with `podman restart pipelines-sandbox-gateway`; a new service-account token needs only the file replaced;
  - "Reading denials": `endpoint_policy` and `managed_credential_unavailable`;
  - troubleshooting rows and Limitations.
- `.sandbox/profiles/lib/claude/README.md`: the `gh-token` wording (around line 49).

**Acceptance:** the setup, the add-a-credential procedure and the read-only service account are documented, and `git grep -n gh-token .sandbox` matches only text that ADR 0004 marks as superseded.

### 5. Integration checks and verification on the rootful machine

**File:** `.sandbox/test/integration/sandbox_network_integration.rb`. New checks:
- **Agent environment:** `env` shows each `PHANTOMS` name with its phantom value and no `^OP_` variable, and `command -v op` fails.
- **Real values absent:**
  - The host gets each real value with `podman exec --env HOME=/tmp/home pipelines-sandbox-gateway gateway-op-read <args from the policy snapshot>` and keeps it in a 600 temp file.
  - The agent's `env` and `/proc/1/environ`, read back on the host, don't contain it.
  - `podman export <agent> | grep -aqF -f <file>` finds nothing.
- **Injection works:**
  - `curl https://api.github.com/user` returns 200, and so does `gh api user`.
  - `…/pipelines.git/info/refs?service=git-receive-pack` returns 200. The repo is public, so only receive-pack proves authentication.
  - `GET /v1/models` returns 200 on each of OpenAI and Mistral that is configured.
- **Refusals:**
  - `api.github.com/repos/other/repo` with the phantom returns 403, and the gateway logs `endpoint_policy` with that path.
  - `api.openai.com/v2/x` returns 403.
  - `example.com` with the phantom returns 403 `host_denied`.
- **Service account:**
  - `/run/gateway/op-token` exists in the gateway and is absent in the agent.
  - `op vault list --format=json` run in the gateway shows exactly one vault.
- **The existing 15 checks still pass on nono 0.84.**

**Manual**, recorded in ADR 0004 Verification with the date and versions:
- in a real `attach-worktree` session: `git push` of a scratch branch and `gh pr create --draft`, then close the PR and delete the branch;
- `bundle install`, `pnpm install` and `rbs collection install` still work through the 0.84 gateway;
- a streaming `ruby_llm` request;
- rotate a secret in 1Password: the new value works within the TTL (or right after `podman restart`), and the agent's container `Id` is unchanged.

**Acceptance:** every check in the script passes, and ADR 0004 Verification is filled in.

## Checks

- `for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done` (on the host, from the primary checkout)
- `ruby .sandbox/test/integration/sandbox_network_integration.rb <agent-image>` (manual, rootful machine)
- `bash -n .sandbox/gateway/entrypoint.sh .sandbox/gateway/op-read.sh .sandbox/bin/attach-worktree .sandbox/bin/recreate-worktree`, and `nono profile validate .sandbox/gateway/policy.json`
- `bundle exec rubocop` and `bundle exec archspec check --check-todo` (pass trivially; nothing in `app/` or `lib/` changes)
- Not affected: rspec, steep/rbs/rigor, brakeman/bundle-audit, pnpm. No `archspec reflect`.

## Requirement → step

| Requirement | Step |
|---|---|
| Policy declares custom credentials; the repo holds only `op://` references | 1 |
| Service-account token only in the gateway, delivered like the proxy token (600, read-only mount) | 1, 2 |
| Agent holds only phantoms; searching its environment and filesystem finds nothing | 2, 3, 5 |
| `gh api user`, `gh pr create --draft`, `git push`, an OpenAI/Mistral call | 1, 5 |
| A phantom outside its mapping on a credential host is refused and logged, never sent with the real value | 1, 5 |
| No `OP_*` variables and no `op` in the agent | 2, 3, 5 |
| Rotation without rebuilding or restarting agents | 1 (TTL), 4, 5 |
| `gh-token` no longer passed to agents | 2, 3 |
| Service account read-only, scoped to the agent's credentials; docs cover setup and adding a credential | 4, 5 |
| ADR 0002 Limitations updated / new ADR | 4 |
| `sandbox_network_integration.rb` covers the phantom and injection checks | 5 |
| nono upgraded to 0.84.0 (gateway pin and host) | 1, 5 |

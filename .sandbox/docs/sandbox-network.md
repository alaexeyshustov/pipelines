# Sandbox egress gateway

Agents started by `.sandbox/bin/attach-worktree` reach the network only through
one shared gateway, `pipelines-sandbox-gateway`, which runs `nono proxy` with a
dedicated CA and the allowlist in `.sandbox/gateway/policy.json`. It also holds
the GitHub, OpenAI and Mistral credentials: agents carry phantoms, and the
gateway reads the real values from 1Password. Rationale and limits:
[ADR 0002](adr/0002-egress-gateway-nono-vm-firewall.md) and
[ADR 0004](adr/0004-credential-injection-at-the-gateway.md).

Requires a rootful `podman machine` (the only one), the active Podman connection
pointing at it, and macOS. Nothing else needs installing: the helper is Ruby
stdlib, nono and the 1Password CLI run inside the gateway image. The host's
nono (`brew upgrade nono`) should match the gateway's pin (0.84.0), or the
nono-dependent tests skip.

## Topology

```text
agent A --+
          +-- pipelines-sandbox-net --+-- gateway (nono :3128, Ollama relay :11434)
agent B --+   (no DNS, metric=200)     |        |
                                       |        +-- default network -- allowed HTTPS hosts
                                       |        +-- host.containers.internal:11434 (Ollama)
browser -- 127.0.0.1:<port> -- agent:3000
```

The VM table `inet pipelines_sandbox` matches only the sandbox bridge: replies
to established connections pass (the published app port), new connections that
are routed or aimed at the VM/host are dropped. Agent-to-gateway traffic is L2
and bypasses nft (`br_netfilter` is off); it is limited by the gateway's
listeners and `ip_forward=0`. Bypassing the proxy variables therefore gets an
agent nowhere: there is no DNS and no route.

## One-time setup

State lives in `~/.config/pipelines-sandbox` (mode 700; the helper refuses
anything wider):

```text
~/.config/pipelines-sandbox/
  ca/ca-cert.pem    CA certificate (agents get this one only)
  ca/ca-key.pem     CA key, mode 600 (gateway only)
  op-token          1Password service-account token (ops_...), mode 600;
                    replace it and the next attach recreates only the gateway
  policy.json       snapshot of .sandbox/gateway/policy.json (generated)
  proxy-token       nono password, mode 600 (generated once; delete it to
                    rotate, and the next attach replaces the gateway and agent)
  lock              flock file
```

### CA

A dedicated CA, never added to the macOS Keychain (the host must not trust it):

```bash
mkdir -p -m 700 ~/.config/pipelines-sandbox/ca
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
  -out ~/.config/pipelines-sandbox/ca/ca-key.pem
chmod 600 ~/.config/pipelines-sandbox/ca/ca-key.pem
openssl req -x509 -new -key ~/.config/pipelines-sandbox/ca/ca-key.pem -days 3650 \
  -subj "/CN=pipelines-sandbox CA" -addext basicConstraints=critical,CA:TRUE \
  -out ~/.config/pipelines-sandbox/ca/ca-cert.pem
chmod 700 ~/.config/pipelines-sandbox
```

`genpkey` writes a PKCS#8 key (`BEGIN PRIVATE KEY`), which the helper requires.
Replacing the CA changes both fingerprints: the gateway is rebuilt and agents
are replaced on their next attach.

### Credentials

The gateway reads three secrets from the 1Password Environment `pipelines`, the
one `SANDBOX_OP_ENVIRONMENT` reads (test-scoped keys only). Each is named after
the variable it replaces in the agent:

| Secret in `pipelines` | Used for |
|---|---|
| `GH_TOKEN` | `gh`, GraphQL and `git push` |
| `OPENAI_API_KEY` | OpenAI |
| `MISTRAL_API_KEY` | Mistral |

`op` cannot read one secret of an Environment, so the wrapper lists the whole
Environment and picks the secret by name; exactly one must match.

The GitHub secret is a fine-grained PAT, resource owner `alaexeyshustov`,
repository `alaexeyshustov/pipelines` only, with:

| Permission | Access |
|---|---|
| Contents | Read and write |
| Issues | Read and write |
| Pull requests | Read and write |
| Actions | Read |
| Metadata | Read |

The wrapper refuses a value that does not start with `github_pat_`: `/graphql`
is allowed and cannot be path-scoped, so only a fine-grained token's repository
scope limits GitHub access.

`op service-account create` requires `--vault` or `--can-create-vaults` and
cannot grant access to a 1Password Environment (and a service account's vault
and Environment permissions cannot be edited after creation). Create the
`pipelines-sandbox-gateway` service account on 1Password.com (**Developer >
Service accounts**), grant it read-only access to the `pipelines` Environment
with no vaults, set a 90-day expiry if available, and save the one-time token
with mode 600:

```bash
install -m 600 /dev/null ~/.config/pipelines-sandbox/op-token
pbpaste > ~/.config/pipelines-sandbox/op-token   # or edit the file
```

The account can read every secret in `pipelines`, not only the three above. Agents
already receive all of them through `SANDBOX_OP_ENVIRONMENT`, so the gateway
learns nothing an agent does not have (see ADR 0004).

Every other secret in `pipelines` stays with the agents, for example:

- `ANTHROPIC_API_KEY`: api.anthropic.com also carries Claude Code's own OAuth
  traffic, so it isn't injected (a known leak path, ADR 0004).
- `YAHOO_API_KEY`: an IMAP app password, which isn't HTTP. IMAP (port 993) cannot pass the HTTP egress gateway either, so Yahoo is unreachable from a sandbox.
- `GMAIL_API_CLIENT_ID`, `GMAIL_API_CLIENT_SECRET` and `GMAIL_API_PROJECT_ID`:
  Google OAuth client credentials travel in the token-request body, not a header.

It must start with `ops_`. `ensure` refuses a missing, wider-than-600 or
non-`ops_` file. Agents get `GH_TOKEN`, `OPENAI_API_KEY` and `MISTRAL_API_KEY`
as fixed phantom values; they never get `OP_*` or `op`.

### Rotation

If the service-account token has an expiry (e.g. 90 days), rotate before then:
the credential check runs only when `ensure` creates or starts the gateway, so
after expiry a running gateway silently returns 503s.

A secret rotated in the `pipelines` Environment takes effect within 15 minutes (the capture's
`cache_ttl_secs`), or immediately after `podman restart pipelines-sandbox-gateway`.
No agent is touched. For a new service-account token, replace the file: the next
attach (or `sandbox-network ensure`) recreates only the gateway (the gateway
fingerprint changes); agents are left alone. Replace it by rename, not in place.

### Migrating from `gh-token`

Every box started before this change holds the real PAT, and boxes started with
`SANDBOX_OP_ENVIRONMENT` hold the real OpenAI and Mistral keys.

1. Put a **new** fine-grained PAT and **new** test-scoped OpenAI and Mistral
   keys into `pipelines` as `GH_TOKEN`, `OPENAI_API_KEY` and `MISTRAL_API_KEY`.
2. Create the read-only service account with access to `pipelines` only (see
   Credentials), and save its token to `~/.config/pipelines-sandbox/op-token`
   with mode 600 and the `ops_` prefix. Without it `ensure` fails with "token
   not found".
3. Revoke the old PAT and the old OpenAI and Mistral keys.
4. Delete `~/.config/pipelines-sandbox/gh-token`.
5. Attach or `recreate-worktree` every box.

The three names stay in the Environment; attach skips them.

`ensure` warns while a `gh-token` file exists. It never reads its value.

## Adding a credential

1. Put the secret in the `pipelines` Environment, named after the variable the
   agent uses (`NAME`, matching `^[A-Z_][A-Z0-9_]*$`).
2. In `.sandbox/gateway/policy.json`: add the route name to `network.credentials`;
   a `network.custom_credentials.<name>` entry (`upstream`, `credential_key`
   `cmd://<name>`, `env_var`, `endpoint_rules`; `inject_mode: basic_auth` for
   git); and `credential_capture.<name>` with `command`
   `["/usr/local/bin/gateway-op-read", …, "pipelines", "<NAME>"]`, `timeout_secs` 15 and
   `cache_ttl_secs` 900.
3. Give the upstream host an `allow_domain` object whose endpoints contain the
   route's `endpoint_rules`. Without it nono keeps the host out of the allowlist.
4. Add the `env_var` and a fixed phantom to `PHANTOMS` in
   `.sandbox/bin/sandbox_network.rb`, and the name to the skip list in
   `.sandbox/bin/attach-worktree`, so the Environment's copy is not passed to the agent. The phantom names are part of the agent
   fingerprint, so agents are replaced on their next attach.
5. `nono profile validate .sandbox/gateway/policy.json`.

## Extending the allowlist

Edit `.sandbox/gateway/policy.json` in the **primary checkout** (the helper
snapshots that copy; a clone's copy has no effect). A host is either a bare
string (all methods, all paths) or an object with endpoint rules:

```json
{
  "domain": "pypi.org",
  "endpoints": [
    { "method": "GET", "path": "/" },
    { "method": "GET", "path": "/**" }
  ]
}
```

Rules for paths:

- `/x` matches only `/x`; `/x/**` matches everything below it, not `/x`
  itself. List both (`/` and `/**`, or `/x` and `/x/**`).
- No brace patterns (`/x/{a,b}`): list each variant. Git repositories need both
  `/owner/repo/**` and `/owner/repo.git/**`.
- Use `"method": "*"` for any method.

Validate before attaching:

```bash
nono profile validate .sandbox/gateway/policy.json
nono why --profile .sandbox/gateway/policy.json --host https://pypi.org/simple/rake/   # ALLOWED
nono why --profile .sandbox/gateway/policy.json --host https://example.com             # DENIED
```

The next `attach-worktree` (or `sandbox-network ensure`) sees the new gateway
fingerprint, builds the new image, then replaces only the gateway. Running agent
sessions stay up; their connections drop briefly while the gateway restarts.

## Reading denials

```bash
podman logs pipelines-sandbox-gateway 2>&1 | grep 'proxy request denied'
```

The line carries the host, method, path and a `denial_category`
(`host_denied` for an unlisted host; `endpoint_policy` for a path or method
outside the rules, including a credential host's unmapped paths;
`managed_credential_unavailable` when `gateway-op-read` failed, which the agent
sees as a 503). A 403 in the agent with no matching line
did not come from the gateway. For path or method denials, compare the request
against the endpoint rules with `nono why --host <url>`.

nono refuses any intercepted path containing an encoded slash (`%2F`) with
`denial_category=endpoint_policy`, whatever the rules say, and `nono why`
does not show this. A host whose clients send such paths has to be a plain
(tunnelled) entry. That's why `registry.npmjs.org` is plain: pnpm fetches
every scoped package as `/@scope%2Fname`.

## Ollama

Agents reach the host's Ollama at `http://sandbox-gateway.internal:11434/v1`
(`OLLAMA_API_BASE`); the gateway relays to `host.containers.internal:11434`.
The `.internal` alias matters: Ollama answers 403 to a Host header that isn't
local, and it accepts `*.internal`. Ollama must be listening on a host address
Podman's VM can reach. The alias is in `NO_PROXY`, so the request bypasses nono.

## Limitations

- Allowed hosts remain leak paths (model and Google APIs accept any key); GitHub
  is limited by the PAT's repository scope. The Anthropic key and other
  `SANDBOX_OP_ENVIRONMENT` secrets still reach the agent.
- A phantom sent to another allowed host is forwarded unchanged; it is worthless
  there. nono cannot refuse by header content.
- The service-account token is out of nono's environment, not out of its reach
  (same uid, readable mount). A 1Password outage means 503 on the credentialed hosts.
- npm is tunnelled, so the gateway doesn't block `npm publish`; it needs an
  npm token the agent doesn't have. RubyGems stays `GET`/`HEAD` only.
- All agents share one bridge and can reach each other's dev servers.
- IMAP and other non-HTTP protocols do not work; Gemini is not allowed.
- Never `podman start` an agent by hand: the nft table does not survive a VM
  reboot and only `attach-worktree` reconciles it.
- Running sessions are replaced on their next attach after a launch-config
  change (new CA, gateway address, run-agent arguments).
- Old gateway images are not pruned (`podman images localhost/pipelines-sandbox-gateway`).

## Troubleshooting

All messages are prefixed `Sandbox network error:`.

| Message | Fix |
|---|---|
| `The egress CA is missing in …` | Run the CA commands above. |
| `… must have mode 600 (chmod 600 …)` | `chmod 600` the key or token; `chmod 700` the state directory. |
| `… must be a PKCS#8 key` / `is not a CA certificate` / `does not match` | Recreate the CA with the commands above. |
| `1Password service-account token not found` / `must hold a 1Password service-account token` | Create the service account and `op-token` as above. |
| `Warning: credential … is unavailable` (from `ensure`) | The token is expired or revoked, the service account cannot read the `pipelines` Environment, the secret is missing, duplicated or empty, the GitHub value does not start with `github_pat_`, or 1Password is unreachable or the check timed out (15 s). Run `podman exec pipelines-sandbox-gateway timeout 15 gateway-op-read --check <args>` to see why; egress to other hosts still works. |
| `Warning: …/gh-token is no longer used` | Follow Migrating from `gh-token`. |
| `run-agent owns …` | Drop the `--env`/`-e` (any spelling, including `-ie NAME`) for a phantom, `OP_*` or `*` name, and `--env-host`, `--env-file`, `--env-merge` or `--secret …type=env`. |
| `Rootless Podman is not supported` | `podman machine set --rootful`, restart the machine. |
| `Expected exactly one podman machine` / `must be rootful` | Keep one machine, rootful. |
| `The active Podman connection … is not the local rootful machine` | Unset `CONTAINER_HOST`/`CONTAINER_CONNECTION` or use `podman system connection default <machine>-root`. |
| `… exists but is not managed by sandbox-network` | A container or network with the gateway's name is not ours; remove or rename it. |
| `… is internal` / `has DNS enabled` / `needs the option metric=200` | `podman network rm pipelines-sandbox-net`; it is recreated on the next attach. |
| `Gateway … did not become ready` | `podman logs pipelines-sandbox-gateway` (the entrypoint exits if nono or the relay dies). |
| `Run sandbox-network from the primary checkout` | Run the helpers from the main checkout, not a clone. |

After a VM reboot, agents are not restarted: run `attach-worktree` again. It
reconciles the gateway and firewall before the agent starts.

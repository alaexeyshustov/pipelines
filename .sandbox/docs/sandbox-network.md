# Sandbox egress gateway

Agents started by `.sandbox/bin/attach-worktree` reach the network only through
one shared gateway, `pipelines-sandbox-gateway`, which runs `nono proxy` with a
dedicated CA and the allowlist in `.sandbox/gateway/policy.json`. It also holds
the GitHub, OpenAI and Mistral credentials: agents carry phantoms, and the host
pushes the real values into the gateway with `sandbox-network load-credentials`.
Agents get no 1Password value. Rationale and limits:
[ADR 0002](adr/0002-egress-gateway-nono-vm-firewall.md) and
[ADR 0004](adr/0004-credential-injection-at-the-gateway.md).

Requires a rootful `podman machine` (the only one), the active Podman connection
pointing at it, and macOS. Nothing else needs installing: the helper is Ruby
stdlib, and nono runs inside the gateway image. The gateway has no 1Password
CLI; the host needs `op`, signed in. The host's nono (`brew upgrade nono`) should match the gateway's pin (0.84.0), or the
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

The host reads three secrets from the 1Password Environment `pipelines` (or the
one `SANDBOX_OP_ENVIRONMENT` names; test-scoped keys only) and pushes them into
the gateway. Each is named after the variable it replaces in the agent:

| Secret in `pipelines` | Used for |
|---|---|
| `GH_TOKEN` | `gh`, GraphQL and `git push` |
| `OPENAI_API_KEY` | OpenAI |
| `MISTRAL_API_KEY` | Mistral |

Sign in to 1Password in your own shell first. Nothing in the sandbox signs in
for you:

```bash
eval "$(op signin)"
.sandbox/bin/sandbox-network load-credentials   # or just attach-worktree
```

With op 2.42.0 and a manually added account, a signed-out op fails at once
("You are not currently signed in", checked 2026-12-22 under a pseudo-terminal)
and does not prompt. With no account configured at all, op asks whether to add one.

`load-credentials` reads the Environment on the host (`op environment secret
list <env> --reveal --format=json`), keeps exactly one secret per name above,
runs `ensure`, sends the values to the gateway's `/run/creds` tmpfs through
`podman exec -i … gateway-cred-store`, and checks each one. `attach-worktree`
calls it before it touches anything, so a signed-out `op` stops attach with
nothing changed. A missing, duplicated, empty or over-8-KiB secret warns,
naming it, and the others are still pushed. With `SANDBOX_OP_ENVIRONMENT` set
to an empty string it reads nothing, pushes nothing, and only runs `ensure` and
the checks. It never touches an agent.

The GitHub secret is a fine-grained PAT, resource owner `alaexeyshustov`,
repository `alaexeyshustov/pipelines` only, with:

| Permission | Access |
|---|---|
| Contents | Read and write |
| Issues | Read and write |
| Pull requests | Read and write |
| Actions | Read |
| Metadata | Read |

`gateway-cred-read` refuses a GitHub value that does not start with `github_pat_`:
`/graphql` is allowed and cannot be path-scoped, so only a fine-grained token's
repository scope limits GitHub access.

Agents get no other Environment secret: `RAILS_MASTER_KEY`, `YAHOO_API_KEY`,
`GMAIL_API_*` and the rest stay on the host. They hold `GH_TOKEN`,
`OPENAI_API_KEY` and `MISTRAL_API_KEY` as fixed phantom values and never get
`OP_*` or `op`. Without `RAILS_MASTER_KEY` a sandbox's dev server cannot decrypt
the encrypted columns of its database copy (`email_connectors`, the Google token
store).

### Rotation

Change the value in `pipelines`, then run `sandbox-network load-credentials` (or
attach any box). The new value reaches every agent within 30 s (the capture's
`cache_ttl_secs`); no agent is touched. `podman restart` of the gateway empties
the credentials until the next push, and the gateway returns 503 meanwhile.
Two pushes that run at the same time can land out of order and leave a stale
value until the next push.

### Migrating from `gh-token`

Every box started before this change holds the real PAT, and boxes started with
`SANDBOX_OP_ENVIRONMENT` hold the real OpenAI and Mistral keys, the Yahoo app
password, the Gmail OAuth client secret and `RAILS_MASTER_KEY`.

1. Put a **new** fine-grained PAT and **new** test-scoped OpenAI and Mistral
   keys into `pipelines` as `GH_TOKEN`, `OPENAI_API_KEY` and `MISTRAL_API_KEY`.
2. Revoke the old PAT and the old OpenAI and Mistral keys.
3. Delete `~/.config/pipelines-sandbox/gh-token`.
4. Delete the Anthropic API key secret from `pipelines`: the app no longer reads it.
5. Rotate the cheap secrets boxes held: a new Yahoo app password into
   `YAHOO_API_KEY` and a new Gmail OAuth client secret into
   `GMAIL_API_CLIENT_SECRET`, then revoke the old ones. `RAILS_MASTER_KEY` is
   kept (rotating it means re-encrypting the credentials file and the rows).
6. `recreate-worktree` every box that ran with `SANDBOX_OP_ENVIRONMENT`: its home
   volume and clone may hold old values in transcripts or files. Attaching is
   enough for the other boxes; their launch config changed, so they are replaced.

`ensure` warns while a `gh-token` file exists. It never reads its value.

## Adding a credential

1. Put the secret in the `pipelines` Environment, named after the variable the
   agent uses (`NAME`, matching `^[A-Z_][A-Z0-9_]*$`).
2. In `.sandbox/gateway/policy.json`: add the route name to `network.credentials`;
   a `network.custom_credentials.<name>` entry (`upstream`, `credential_key`
   `cmd://<name>`, `env_var`, `endpoint_rules`; `inject_mode: basic_auth` for
   git); and `credential_capture.<name>` with `command`
   `["/usr/local/bin/gateway-cred-read", …, "<NAME>"]`, `timeout_secs` 5 and
   `cache_ttl_secs` 30.
3. Give the upstream host an `allow_domain` object whose endpoints contain the
   route's `endpoint_rules`. Without it nono keeps the host out of the allowlist.
4. Add the `env_var` and a fixed phantom to `PHANTOMS` in
   `.sandbox/bin/sandbox_network.rb`; `load-credentials` pushes every `PHANTOMS`
   name. The phantom names are part of the agent fingerprint, so agents are
   replaced on their next attach.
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
`managed_credential_unavailable` when the value is not loaded or `gateway-cred-read`
failed, which the agent sees as a 503). A 403 in the agent with no matching line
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
  is limited by the PAT's repository scope. The profile's Claude OAuth token is
  mounted into every box, by design.
- A phantom sent to another allowed host is forwarded unchanged; it is worthless
  there. nono cannot refuse by header content.
- nono can read `/run/creds` (same uid), and its audit log records the capture
  argv and stderr, which carry names only. A gateway that was (re)started holds
  no credentials until the next push, so the credentialed hosts return 503.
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
| `… must have mode 600 (chmod 600 …)` | `chmod 600` the key; `chmod 700` the state directory. |
| `… must be a PKCS#8 key` / `is not a CA certificate` / `does not match` | Recreate the CA with the commands above. |
| `Could not read the 1Password Environment …` / `op is not installed` | Run `eval "$(op signin)"` in this terminal (or install `op`) or check that the Environment exists, then run `load-credentials` or attach again. Nothing was changed. |
| `op returned unreadable output for …` | `op environment secret list <env> --reveal --format=json` printed something that isn't a list of secrets; run it by hand (it prints values) and check the Environment name. |
| `Warning: the gateway holds no credentials …` (from `ensure` or `run-agent`) | The gateway was created, started or replaced and has had no push. Run `sandbox-network load-credentials` (or attach-worktree). |
| `Warning: credential … is unavailable` (from `load-credentials`) | The secret is missing, duplicated or empty in the Environment, or the GitHub value does not start with `github_pat_`. Fix it in 1Password and run `load-credentials` again; egress to other hosts still works. `podman exec pipelines-sandbox-gateway gateway-cred-read --check <args>` says which. |
| `run-agent refuses …` (a flag sits right before `--`) | A flag that sits right before `--` could take it as its value. Write it as `--flag=value`. |
| `Warning: … it is not pushed` | The secret is missing, duplicated, empty, not text, over 8 KiB or contains CR, LF or NUL. Fix it in 1Password, then run `load-credentials` again; until then the gateway keeps its previous value. |
| `podman exec -i failed: gateway-cred-store: …` | The gateway refused the batch and stored nothing (a bad name, value or count, or a directory that is not mode 700). The message names the secret, never the value. Fix it and run `load-credentials` again; attach stops until it succeeds. |
| `Warning: …/gh-token is no longer used` | Follow Migrating from `gh-token`. |
| `run-agent owns …` | Drop the `--env`/`-e` (any spelling, including `-ie NAME`) for a phantom, `OP_*`, `RAILS_MASTER_KEY`, `SECRET_KEY_BASE` or `*` name, and `--env-host`, `--env-file`, `--env-merge` or `--secret …type=env`. |
| `Rootless Podman is not supported` | `podman machine set --rootful`, restart the machine. |
| `Expected exactly one podman machine` / `must be rootful` | Keep one machine, rootful. |
| `The active Podman connection … is not the local rootful machine` | Unset `CONTAINER_HOST`/`CONTAINER_CONNECTION` or use `podman system connection default <machine>-root`. |
| `… exists but is not managed by sandbox-network` | A container or network with the gateway's name is not ours; remove or rename it. |
| `… is internal` / `has DNS enabled` / `needs the option metric=200` | `podman network rm pipelines-sandbox-net`; it is recreated on the next attach. |
| `Gateway … did not become ready` | `podman logs pipelines-sandbox-gateway` (the entrypoint exits if nono or the relay dies). |
| `Run sandbox-network from the primary checkout` | Run the helpers from the main checkout, not a clone. |

After a VM reboot, agents are not restarted: run `attach-worktree` again. It
reconciles the gateway and firewall before the agent starts.

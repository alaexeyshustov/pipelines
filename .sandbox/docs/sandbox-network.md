# Sandbox egress gateway

Agents started via `.sandbox/bin/wt-init` (and attached with `.sandbox/bin/wt-attach`) reach the network only through `pipelines-sandbox-gateway` (`nono proxy` + dedicated CA + `.sandbox/gateway/policy.json`). Rationale: [sandbox ADR 0002](adr/0002-egress-gateway-nono-vm-firewall.md). Requires macOS + one rootful `podman machine` as the active connection.

## Topology & invariants
- Bridge `pipelines-sandbox-net` (`--disable-dns`, `metric=200`, `io.pipelines.sandbox.network=shared`); gateway IP = `subnets[0].gateway + 1` (IPv4 only, refused if held by another container). Profile name `sandbox` is reserved and refused everywhere.
- VM nftables table `inet pipelines_sandbox` allows established/related replies (published app port) and drops new `forward`/`input` from the bridge. Agent-to-gateway traffic is L2 (`br_netfilter` off), constrained by gateway listeners (`:3128` nono, `:11434` Ollama `socat` relay) and `ip_forward=0`.
- The dev image sets `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`, `BUNDLE_SSL_CA_CERT`, `GIT_SSL_CAINFO`, `NODE_EXTRA_CA_CERTS`, `NODE_USE_ENV_PROXY=1`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` as `ENV`, so every process in the box, a `podman exec` session included, trusts the gateway CA. `sandbox-entrypoint` (`configure_sandbox_ca`) only installs the certificate and refuses to start without it or `HTTPS_PROXY`.
- `wt-cleanup` (and `cleanup_finished`) also prunes unused agent images (skipped if Podman unreachable); `wt-remove` keeps them; old gateway images (`localhost/pipelines-sandbox-gateway:*`) are pruned manually.

## One-time setup (`~/.config/pipelines-sandbox`, mode 700)
Files: `ca/ca-cert.pem` (agents + gateway), `ca/ca-key.pem` (600, gateway only), `policy.json` (generated snapshot), `proxy-token` (600, delete to rotate), `lock`.

**CA (ECDSA P-256 PKCS#8 — never add to macOS Keychain):**
```bash
mkdir -p -m 700 ~/.config/pipelines-sandbox/ca
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out ~/.config/pipelines-sandbox/ca/ca-key.pem
chmod 600 ~/.config/pipelines-sandbox/ca/ca-key.pem
openssl req -x509 -new -key ~/.config/pipelines-sandbox/ca/ca-key.pem -days 3650 \
  -subj "/CN=pipelines-sandbox CA" -addext basicConstraints=critical,CA:TRUE -out ~/.config/pipelines-sandbox/ca/ca-cert.pem
chmod 700 ~/.config/pipelines-sandbox
```

**Credentials ([sandbox ADR 0004](adr/0004-credential-injection-at-the-gateway.md)):** sign in on the host first with `eval "$(op signin)"`. `wt-init` and `wt-attach`, or `sandbox-network load-credentials` on its own, reads `GH_TOKEN`, `OPENAI_API_KEY` and `MISTRAL_API_KEY` from the 1Password Environment named by `SANDBOX_OP_ENVIRONMENT` (default `pipelines`; empty skips the read), runs `ensure`, and pushes them into the gateway's `/run/creds` tmpfs. Agents hold only phantoms and get no 1Password value. `GH_TOKEN` must be a fine-grained PAT (`github_pat_`) scoped to `alaexeyshustov/pipelines` (Contents/Issues/PRs RW; Actions/Metadata R). A rotation takes effect within 30 s of the next push; a gateway restart empties the credentials until then. Signed out, op 2.42 fails at once ("You are not currently signed in") instead of prompting. Migrating from `gh-token`: follow ADR 0004's Migration; `ensure` warns while `gh-token` exists.

## Extending `.sandbox/gateway/policy.json` (primary checkout only)
- Bare string host = tunnelled (all methods/paths). Object with `endpoints` = TLS-intercepted (`{"method": "GET"|"*", "path": "/"}`).
- `/x/**` does not match `/x` (list both); no brace patterns; git repos need `/owner/repo/**` and `/owner/repo.git/**`.
- nono rejects intercepted paths with `%2F` (`endpoint_policy`, not shown by `nono why`) — hence `registry.npmjs.org` is tunnelled for pnpm scoped packages.
- Validate: `nono profile validate .sandbox/gateway/policy.json` and `nono why --profile .sandbox/gateway/policy.json --host <url>`. Next `wt-init` or `wt-attach` rebuilds/replaces only the gateway (running agents stay up).

## Denials & Ollama
- Denials: `podman logs pipelines-sandbox-gateway 2>&1 | grep 'proxy request denied'` (`host_denied` vs `endpoint_policy`). A credential the gateway doesn't hold shows as `managed_credential_unavailable` (503).
- Ollama: `OLLAMA_API_BASE=http://sandbox-gateway.internal:11434/v1` (in `NO_PROXY`; `.internal` satisfies Ollama's local `Host` check).

## Troubleshooting (`Sandbox network error: ...`)
- **CA / mode errors:** rerun CA commands, ensure `chmod 700` dir / `chmod 600` key.
- **`Could not read the 1Password Environment …` / `op is not installed`:** run `eval "$(op signin)"` (or install `op`) and check that the Environment exists; nothing was changed.
- **`the gateway holds no credentials` / `credential … is unavailable`:** run `sandbox-network load-credentials` (or `wt-init`/`wt-attach`).
- **`… it is not pushed`:** fix that secret in 1Password and push again; until then the gateway keeps its previous value.
- **`podman exec -i failed: gateway-cred-store: …`:** the store refused the batch (the message names only the secret); push again.
- **`… sits right before --`:** write that flag as `--flag=value`.
- **`run-agent owns …`:** drop `--env` for a phantom, `OP_*`, `RAILS_MASTER_KEY`, `SECRET_KEY_BASE` or `*` name, and `--env-host`, `--env-file`, `--env-merge` or `--secret type=env`.
- **Rootless / machine / connection errors:** keep one rootful `podman machine` (`podman machine set --rootful`), unset `CONTAINER_HOST`/`CONTAINER_CONNECTION`, or `podman system connection default <machine>-root`.
- **Network mismatch (`internal` / DNS / `metric=200`):** `podman network rm pipelines-sandbox-net` (recreated on next `wt-init`).
- **Gateway not ready:** inspect `podman logs pipelines-sandbox-gateway`.
- **Primary checkout error:** run helpers from the main checkout, never a clone.
- **After VM reboot:** run `wt-init` (never `podman start`) so nftables rules are reconciled; it starts the stopped box after `load-credentials`.

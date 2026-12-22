# Sandbox egress gateway

Agents started via `.sandbox/bin/attach-worktree` reach the network only through `pipelines-sandbox-gateway` (`nono proxy` + dedicated CA + `.sandbox/gateway/policy.json`). Rationale: [sandbox ADR 0002](adr/0002-egress-gateway-nono-vm-firewall.md). Requires macOS + one rootful `podman machine` as the active connection.

## Topology & invariants
- Bridge `pipelines-sandbox-net` (`--disable-dns`, `metric=200`, `io.pipelines.sandbox.network=shared`); gateway IP = `subnets[0].gateway + 1` (IPv4 only, refused if held by another container). Profile name `sandbox` is reserved and refused everywhere.
- VM nftables table `inet pipelines_sandbox` allows established/related replies (published app port) and drops new `forward`/`input` from the bridge. Agent-to-gateway traffic is L2 (`br_netfilter` off), constrained by gateway listeners (`:3128` nono, `:11434` Ollama `socat` relay) and `ip_forward=0`.
- `configure_sandbox_ca` exports `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`, `BUNDLE_SSL_CA_CERT`, `GIT_SSL_CAINFO`, `NODE_EXTRA_CA_CERTS`, `NODE_USE_ENV_PROXY=1`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`.
- `cleanup_finished` also prunes unused agent images (skipped if Podman unreachable); old gateway images (`localhost/pipelines-sandbox-gateway:*`) are pruned manually.

## One-time setup (`~/.config/pipelines-sandbox`, mode 700)
Files: `ca/ca-cert.pem` (agents + gateway), `ca/ca-key.pem` (600, gateway only), `gh-token` (600, fine-grained PAT), `policy.json` (generated snapshot), `proxy-token` (600, delete to rotate), `lock`.

**CA (ECDSA P-256 PKCS#8 — never add to macOS Keychain):**
```bash
mkdir -p -m 700 ~/.config/pipelines-sandbox/ca
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out ~/.config/pipelines-sandbox/ca/ca-key.pem
chmod 600 ~/.config/pipelines-sandbox/ca/ca-key.pem
openssl req -x509 -new -key ~/.config/pipelines-sandbox/ca/ca-key.pem -days 3650 \
  -subj "/CN=pipelines-sandbox CA" -addext basicConstraints=critical,CA:TRUE -out ~/.config/pipelines-sandbox/ca/ca-cert.pem
chmod 700 ~/.config/pipelines-sandbox
```

**GitHub PAT (`~/.config/pipelines-sandbox/gh-token`, mode 600):** Fine-grained (`github_pat_` prefix required), scoped strictly to `alaexeyshustov/pipelines` (Contents/Issues/PRs RW; Actions/Metadata R). After rotating, run `.sandbox/bin/recreate-worktree <issue>`.

## Extending `.sandbox/gateway/policy.json` (primary checkout only)
- Bare string host = tunnelled (all methods/paths). Object with `endpoints` = TLS-intercepted (`{"method": "GET"|"*", "path": "/"}`).
- `/x/**` does not match `/x` (list both); no brace patterns; git repos need `/owner/repo/**` and `/owner/repo.git/**`.
- nono rejects intercepted paths with `%2F` (`endpoint_policy`, not shown by `nono why`) — hence `registry.npmjs.org` is tunnelled for pnpm scoped packages.
- Validate: `nono profile validate .sandbox/gateway/policy.json` and `nono why --profile .sandbox/gateway/policy.json --host <url>`. Next `attach-worktree` rebuilds/replaces only the gateway (running agents stay up).

## Denials & Ollama
- Denials: `podman logs pipelines-sandbox-gateway 2>&1 | grep 'proxy request denied'` (`host_denied` vs `endpoint_policy`).
- Ollama: `OLLAMA_API_BASE=http://sandbox-gateway.internal:11434/v1` (in `NO_PROXY`; `.internal` satisfies Ollama's local `Host` check).

## Troubleshooting (`Sandbox network error: ...`)
- **CA / token / mode errors:** rerun CA commands, ensure `chmod 700` dir / `chmod 600` key & token, use `github_pat_`.
- **Rootless / machine / connection errors:** keep one rootful `podman machine` (`podman machine set --rootful`), unset `CONTAINER_HOST`/`CONTAINER_CONNECTION`, or `podman system connection default <machine>-root`.
- **Network mismatch (`internal` / DNS / `metric=200`):** `podman network rm pipelines-sandbox-net` (recreated on next attach).
- **Gateway not ready:** inspect `podman logs pipelines-sandbox-gateway`.
- **Primary checkout error:** run helpers from the main checkout, never a clone.
- **After VM reboot:** run `attach-worktree` (never `podman start`) so nftables rules are reconciled.

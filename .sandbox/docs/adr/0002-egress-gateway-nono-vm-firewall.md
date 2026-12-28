# Sandbox ADR 0002: Egress gateway with nono, local CA, and VM firewall

## Status
Accepted (GH #267). Amends [sandbox ADR 0001](0001-podman-sandbox-for-github-issues.md); amended by [sandbox ADR 0003](0003-agent-clones-and-per-box-state.md). Operating guide: [sandbox-network.md](../sandbox-network.md).

## Context
Agents run without permission prompts, making unrestricted egress and the host's full-scope `gh auth token` the primary exfiltration path.

## Decision
- **Shared TLS-intercepting proxy (`pipelines-sandbox-gateway`):** Runs pinned `nono proxy` (`NONO_SHA256_*` pinned as Containerfile ARGs, not fetched) with a dedicated local CA (`~/.config/pipelines-sandbox/ca/`, ECDSA P-256, never added to Keychain). TLS interception enables host + method + path rules (unlike CONNECT-only Squid). Exceptions: `registry.npmjs.org` is tunnelled because nono rejects `%2F` in scoped pnpm paths; `storage.googleapis.com` allows `GET`/`HEAD` under `/chrome-for-testing-public/` for Playwright redirects. Requires `proxy-token` passed via exec env only (never argv; nono refuses `--no-auth` off loopback).
- **Shared non-internal bridge (`pipelines-sandbox-net`, `metric=200`):** `--internal` was rejected (breaks published-port return traffic and injects NXDOMAIN into dual-homed gateway). Agents join only the sandbox bridge with `--dns=127.0.0.1` (fail fast `ECONNREFUSED` instead of 20s firewall drop timeouts) and `--add-host sandbox-gateway:<ip>`.
- **VM nftables (`inet pipelines_sandbox`):** Idempotently reloaded over `podman machine ssh`; matches bridge `iifname`, allows established/related replies, drops new `forward` and `input`. Because `br_netfilter` is off, agent-to-gateway isolation relies on gateway listeners (`:3128` nono, `:11434` Ollama `socat` relay using `sandbox-gateway.internal` so Ollama accepts `Host`) and `net.ipv4.ip_forward=0`.
- **Rootful macOS Podman required:** Helper refuses rootless/multi-machine/mismatched remote connections. Native Linux unsupported.
- **Hardening & primary-only execution:** Gateway runs `--read-only` + `/tmp` and `/run/creds` (700) tmpfs + `--cap-drop ALL` + `no-new-privileges`. Profile name `sandbox` is reserved and refused so `recreate-worktree` (`container rm --force`) can never delete `pipelines-sandbox-gateway`. Helper runs from primary checkout only (no test env override for helper path, preserving the primary-checkout guard), snapshotting policy/token into mode-700 `flock` state dir.
- **Fine-grained PAT (`GH_TOKEN` in the `pipelines` 1Password Environment, injected by the gateway; [ADR 0004](0004-credential-injection-at-the-gateway.md)):** Repo-scoped to `alaexeyshustov/pipelines` (helper enforces `github_pat_` prefix); needed because `/graphql` cannot be path-scoped.
- **Split fingerprints:** Policy edits rebuild/replace only the gateway (building replacement before stopping old); CA/token/gateway-IP changes recreate agents.

## Consequences & Limitations
- Every attach reconciles gateway and nft rules; never `podman start` agents directly.
- Allowed API hosts (Anthropic, OpenAI, Mistral, Google, GitHub repo) remain channels for whatever an agent holds, which is only phantoms ([ADR 0004](0004-credential-injection-at-the-gateway.md)); npm is tunnelled (needs token agent lacks).
- No agent-to-agent isolation on the shared bridge; IMAP and non-HTTP protocols are dropped; Gemini blocked by default.

# Sandbox ADR 0001: Podman sandbox per GitHub issue

## Status
Accepted. Amended by [sandbox ADR 0002](0002-egress-gateway-nono-vm-firewall.md) (egress gateway) [sandbox ADR 0003](0003-agent-clones-and-per-box-state.md) (standalone clones, per-box state) and [sandbox ADR 0005](0005-per-worktree-dev-container.md) (one dev container per worktree, `wt-init`/`wt-attach`).

## Context
Running coding agents with `--dangerously-skip-permissions` requires isolating each GitHub issue's checkout, credentials, and network egress without sharing host state or requiring Postgres/Redis services (the app uses SQLite).

## Decision
- **Per-issue Podman containers:** One standalone clone under `.sandbox/worktrees/` ([sandbox ADR 0003](0003-agent-clones-and-per-box-state.md)) and one long-lived container per clone from the single dev image under `.sandbox/profiles/dev/` (Claude Code and Pi; the per-agent `claude-matt` and `pi` profiles were merged into it by [sandbox ADR 0005](0005-per-worktree-dev-container.md)).
- **GitHub issue registry:** `.sandbox/bin/sandbox.sqlite` (gitignored) tracks `issues`, `worktrees`, and `sandbox_containers` via `gh`. Branch names are deterministic (`<type>/gh-<n>-<slug>`, slug <= 50 chars). `db_helper` runs on host Ruby with global gems (`dry-cli`, `sqlite3`) so it works before `bundle install` and across Ruby upgrades.
- **Tracked `.sandbox/` + primary-only helpers:** Helpers verify structurally (own root has `.git` directory and is not under `.sandbox/worktrees/`) so clone copies are refused. `wt-init` copies untracked files from `.worktreeinclude`, filtering out `node_modules` (per-box volume), the databases (each box seeds its own) and secrets (`.env*`, `credentials.json`, `*token.yaml`); secrets arrive via `SANDBOX_OP_ENVIRONMENT` (1Password).
- **Container guards:** Baked into `/etc/claude-code/managed-settings.json` + `/usr/local/lib/claude-hooks/guard-bash` (cannot live in agent-writable `/root/.claude`). Denies reads of `credentials.json`, `*token.yaml`, `config/*.key`; blocks destructive git; asks before `git push` or `gh` writes (honored under `--dangerously-skip-permissions`). Pattern-based only — real control is omitting secrets from the mount.
- **`linux/amd64` containers (Rosetta on Apple Silicon):** `sqlite-vec` publishes Linux ARM as `arm64-linux`, which `aarch64-linux` Ruby skips. Arch is embedded in image tags and bundle/`node_modules` volume names.
- **rtk:** Pinned release + checksums in Containerfiles; `rtk init -g --auto-patch` runs per session.
- **Egress:** All outbound traffic goes through the shared gateway ([sandbox ADR 0002](0002-egress-gateway-nono-vm-firewall.md)); agents hold only phantom credentials, and the gateway injects the real ones, which the host pushes from its own 1Password session ([sandbox ADR 0004](0004-credential-injection-at-the-gateway.md)).

## Consequences
- Never `podman start` an agent manually: nftables rules do not survive VM reboot and only `wt-init` reconciles them (`sandbox-network load-credentials` runs before it starts a stopped box, [sandbox ADR 0005](0005-per-worktree-dev-container.md)); `wt-attach` never starts anything.
- Revisit `linux/amd64` if `sqlite-vec` ships `aarch64-linux` gems.
- Old gateway images are not pruned automatically; a rotated credential takes effect at the next `sandbox-network load-credentials` (or `wt-init`/`wt-attach`).

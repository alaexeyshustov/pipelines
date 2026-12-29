# Sandbox ADR 0003: Standalone clones and per-box state

## Status
Accepted (GH #340; amended by PR #383 making `--zed` opt-in). Amends [sandbox ADR 0001](0001-podman-sandbox-for-github-issues.md) and [sandbox ADR 0002](0002-egress-gateway-nono-vm-firewall.md).

## Context
Linked git worktrees mounted the primary `.git` read-write (allowing agents to plant hooks/`core.fsmonitor` or edit `policy.json`), shared Claude home and `pnpm` store persisted poisoned state across boxes, and agents kept excessive Linux capabilities with no pids limit.

## Decision
- **Standalone dissociated clones (`.sandbox/worktrees/<name>`):** `git clone --reference-if-able <primary> --dissociate --no-hardlinks --no-checkout --no-tags --single-branch --branch main` (no alternates/shared inodes; branches return to primary only via GitHub). New branches use `switch --no-track -c <branch> origin/main` so plain `git push` never targets `main`; only `user.name`/`user.email` + `push.autoSetupRemote=true` are set. Clones mount at their exact host path because Claude Code keys project history by mount path. Host leaves origin URL untouched so `session-common.sh` `insteadOf` is the single owner of HTTPS rewriting.
- **Single path classifier (`Worktree.classify`):** Returns `clone`, `legacy` (in primary's `git worktree list`), or `refuse`. `wt-attach`/`wt-recreate`/`wt-init` refuse legacy linked worktrees; `cleanup_finished` deletes clones without running git (chmodding owner-writable first) and warns on unpushed commits by reading ref files directly.
- **No host git/mise/Zed in clones:** Clone `.git/config` and hooks are agent-writable. Host helpers run structurally from primary only, write `.worktreeinclude` files only on fresh clones (rejecting any symlink path component when checking out an existing branch), and never run git/mise in a clone. `--zed` is opt-in (PR #383). Since [sandbox ADR 0005](0005-per-worktree-dev-container.md) `wt-attach --zed` also writes into an existing clone, but only through `podman exec` inside the box (symlinks resolve in the box's mount namespace), never from the host.
- **Per-box state:** Claude home is `<container>-home` (seeded per start, removed by `wt-recreate`/`cleanup_finished`). Shared `pnpm` store was dropped (cross-volume hardlinks don't work and shared index is poisonable) in favor of `node_modules/.pnpm-store` inside the per-box `node_modules` volume. `db_helper` owns all per-box volume names (`bundle`, `node-modules`, `home`).
- **Dev database:** superseded by [sandbox ADR 0005](0005-per-worktree-dev-container.md): `wt-init` no longer copies the primary's databases; each box creates and seeds its own. (Earlier a copy carried plaintext such as email bodies; encrypted columns stayed ciphertext because agents never get `RAILS_MASTER_KEY`.)
- **Agent privileges (`SandboxNetwork.agent_args`):** `--cap-drop ALL --cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID` (`FOWNER`/`FSETID` needed for Mac-user-owned files over virtiofs), `--pids-limit 2048`, `no-new-privileges`. `run_agent` refuses caller privilege/network flag overrides; it scans only the arguments before `--` (refusing a flag that would swallow it), refuses newlines and non-identifier env names, and refuses `--env` for phantoms, `OP_*`, `RAILS_MASTER_KEY` and `SECRET_KEY_BASE` (the last two are also unset in podman's environment). Images set `APT::Sandbox::User "root"` instead of granting `SETUID`/`SETGID`.

## Consequences & Accepted risks
- `wt-recreate` wipes box agent history; `cleanup_finished` deletes unpushed local commits after warning.
- With `--zed`, Zed runs git/`.zed/*`/LSPs on the host against agent-writable clone files; likewise opening a clone in primary Zed or `cd`-ing into one with `mise activate` executes untrusted config (add `.sandbox/worktrees` to Zed `file_scan_exclusions` and never run host git/mise inside a clone).
- Rootful VM with `/Users` mounted and root in container remain accepted until rootless migration.

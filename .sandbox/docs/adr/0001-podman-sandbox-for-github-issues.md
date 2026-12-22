---
status: accepted, amended by 0003
---

# Podman sandbox per GitHub issue, Claude Code profiles only

> **Amended by [ADR 0003](0003-agent-clones-and-per-box-state.md):** the
> mechanism is one standalone clone per issue, not a Git worktree, and the
> Claude home is per box. The "Helpers always resolve the primary" bullet and
> the Usage lines below are updated; the rest stands.

Ported from the propstack `.codex` toolkit: one standalone clone per issue
under `.sandbox/worktrees/`, and one Podman container per (clone, profile)
running Claude Code with `--dangerously-skip-permissions` against that clone.

## Usage

```bash
gem install dry-cli sqlite3            # once per host Ruby
claude setup-token                     # once per host; save to ~/.claude-container/oauth-token
# once per host: the egress CA in ~/.config/pipelines-sandbox, and `eval "$(op signin)"` before attaching
# (the gateway's credentials are pushed by `sandbox-network load-credentials`; see .sandbox/docs/sandbox-network.md)
.sandbox/bin/init-worktree 42          # clone + branch for GitHub issue #42, then attaches
.sandbox/bin/init-worktree --zed 42    # same, but opens Zed instead of attaching
.sandbox/bin/attach-worktree 42        # claude-matt (default); inside Herdr it is detected as claude
.sandbox/bin/recreate-worktree 42 --dry-run
.sandbox/bin/db_helper cleanup_finished   # removes sandboxes whose issues are closed
for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done   # every test file
```

## Decision

- **Issue tracker is GitHub, via `gh`.** Identifiers are `GH-<number>`; every
  entry point accepts `42`, `#42`, `GH-42`, or the issue URL.
- **Branch names are derived deterministically**, not by an LLM: label → type
  (`bug` → `fix`, `refactor` → `refactor`, `documentation`/`chore` → `chore`,
  otherwise `feat`) plus `gh-<number>-<title slug>` (slug ≤ 50 chars). The
  clone is named after the branch without its type prefix.
- **Own SQLite registry** at `.sandbox/bin/sandbox.sqlite` (gitignored, not
  shared with propstack): `issues` caches number/title/state/branch (the
  branch stays stable even if the title is edited later), plus the
  `worktrees` and `sandbox_containers` tables carried over unchanged.
  `cleanup_finished` refreshes each active issue's state with `gh` and
  finishes containers whose issue is `CLOSED`.
- **Claude-only profiles**: `claude-matt` (Matt Pocock skills, default).
  `claude-omcc` (oh-my-claudecode) was removed later. The Codex profiles, Linear lookup,
  Datadog/pup, Postgres/Redis/Elasticsearch wiring, OMX hook and Codex memory
  sync are dropped. The app uses SQLite in `storage/`, so no host database
  services are needed.
- **`.sandbox/` is tracked in this repository** (propstack kept `.codex` as a
  separate nested repo). Helpers always run from the primary checkout, found
  from the script's own path (a structural check, no git). Because
  `.sandbox` is tracked, a clone has its own copies, which must never be run
  (the structural primary check refuses them). `init-worktree` copies the
  untracked files listed in `.worktreeinclude` (dev databases), skipping `node_modules`, which lives on a per-container
  volume, and the secrets (`.env`, `.env.*`, `credentials.json`,
  `*token.yaml`). A basename filter in `init-worktree` enforces this;
  `.worktreeinclude` stays as is because Claude Code's host worktrees still
  use it. Agents get no 1Password secrets (ADR 0004): the gateway's three
  credentials come from `sandbox-network load-credentials`. Worktrees created
  earlier keep their copies.
- **Guards** are baked into the image as Claude Code managed settings
  (`/etc/claude-code/managed-settings.json`) plus the Ruby hook
  `/usr/local/lib/claude-hooks/guard-bash`, sourced from
  `profiles/lib/claude/`. `/root/.claude` is an agent-writable volume, so it
  cannot hold them. They deny Reads of `credentials.json`, `*token.yaml` and
  `config/*.key` (`.env*` and `storage/**` stay readable: worktrees get no
  `.env*`, and agents get no 1Password value); block force pushes,
  `reset --hard`, `clean -f`, `branch -D`, `checkout .` and `restore .`; and
  ask before any `git push` or `gh` write. Probe (2026-11-24, Claude Code
  2.1.303): managed settings load, a hook `ask` is honoured under
  `--dangerously-skip-permissions` (also after rtk's rewrite), exit 2 blocks,
  and the Read denies apply. The limits are pattern matching only; see
  `profiles/lib/claude/README.md`. The real control is keeping secrets out of
  the mount.
- `CLAUDE_CONFIG_DIR=/root/.claude` keeps `.claude.json` on the box's own
  home volume (`<container>-home`), which `recreate-worktree` removes, so
  nothing an agent plants there reaches another box (ADR 0003).
- **Containers run as `linux/amd64`** (Rosetta on Apple Silicon). sqlite-vec
  publishes its Linux ARM gem as `arm64-linux`, which Linux Ruby
  (`aarch64-linux`) never selects, so the app cannot `bundle install` on
  native arm64. The architecture is part of the image tag and of the
  bundle/node_modules volume names so nothing built for another architecture
  is reused. Revisit if sqlite-vec starts publishing `aarch64-linux` gems.
- **rtk** is installed from its pinned release (checksums pinned in the
  Containerfiles), and every session runs `rtk init -g --auto-patch`, giving
  the container the same Bash hook, `RTK.md` and `@RTK.md` import as the host.
  Only the rtk part of the host's global `CLAUDE.md` is reproduced.
- **Agents egress only through a shared gateway** (nono with a dedicated CA, a
  VM firewall on the sandbox bridge; see
  [ADR 0002](0002-egress-gateway-nono-vm-firewall.md)). GitHub auth is one
  shared fine-grained PAT from `~/.config/pipelines-sandbox/gh-token`, not the
  host's `gh auth token`. *Superseded by [ADR 0004](0004-credential-injection-at-the-gateway.md):
  the gateway injects the PAT from 1Password; there is no `gh-token`.*
- `db_helper` runs on the host Ruby with global gems rather than the app's
  bundle, so it works before `bundle install` and across Ruby upgrades.

## Consequences

- Clones are branched from `origin/main`; until `.sandbox/` is merged
  there, run the helpers from the primary checkout (as `init-worktree`
  prints).
- Adding a profile is still just a `profiles/<name>/` directory with a
  `profile.env`, `Containerfile` and `claude-session`.
- Never `podman start` an agent by hand: the firewall table does not survive a
  VM reboot, and only `attach-worktree` reconciles it first.
- Running sessions are replaced on their next attach after the gateway landed,
  because the launch config changed.
- Old gateway images (`localhost/pipelines-sandbox-gateway:<fingerprint>`) are
  not pruned.
- Rotating the PAT only reaches existing sandboxes through `recreate-worktree`.
  *Superseded by ADR 0004: agents get no 1Password secrets; a rotated gateway secret takes effect at the next `load-credentials` push (agents see it within 30 s), with no recreate.*

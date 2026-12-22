---
status: accepted, amended by 0004
---

# One standalone clone and per-box state for each agent

Amends [ADR 0001](0001-podman-sandbox-for-github-issues.md) (mechanism and
helper resolution) and [ADR 0002](0002-egress-gateway-nono-vm-firewall.md)
(agent hardening, where the helper runs from, the #346 limitation).

## Context

GH #340 and #346 found that an agent could reach the host through what the
container mounted or shared:

- The primary checkout's `.git` common directory was mounted read-write. An
  agent could plant a hook or `core.fsmonitor` in the primary's `.git/config`,
  which ran on the Mac the next time the user used git there, and could edit
  `policy.json` or `sandbox_network.rb` through it.
- `init-worktree` writes `.zed/ruby-shell` and `.zed/settings.json` into the
  worktree and opens Zed on it; Zed runs those files on the host.
- The Claude home (`pipelines-<profile>-home`) and the pnpm store
  (`pipelines-sandbox-pnpm-store`) were shared between boxes, so anything an
  agent planted there (a hook, a poisoned package in the store) survived into
  every later box and a `recreate-worktree`.
- Agents ran with every capability except `NET_ADMIN` and `NET_RAW`, and with
  no pids limit.

Egress and the token scope (finding 3) were done in ADR 0002.

## Decision

- **One standalone clone per sandbox**, under `.sandbox/worktrees/<name>`, with
  its own `.git` and the GitHub remote. It is not a `git worktree` of the
  primary, and the primary's `.git` is never mounted. Branches reach the host
  only through GitHub (`git fetch origin <branch>` or `gh pr checkout` in the
  primary).
- **Creating the clone** (`init-worktree`, on the host; the clone is trusted
  only while its branch is new, see "Host files only on a fresh clone"): `git clone --reference-if-able <primary> --dissociate --no-hardlinks
  --no-checkout --no-tags --single-branch --branch main <origin-url>`, then the
  default fetch refspec is restored and `remote.origin.tagOpt` removed.
  `--dissociate` copies the objects (about 23 MB), so the clone borrows nothing
  from the primary: no alternates, and no breakage when the primary prunes
  objects only the clone references. `--shared` and hardlinked local clones are
  ruled out for the same reason, and because root in the container could
  rewrite an inode shared with the primary.
  - Branch on GitHub: fetched and checked out tracking `origin/<branch>`; a
    warning is printed when the primary has a local branch with commits that
    are not in the clone.
  - Branch only local in the primary (legacy): fetched from the primary.
  - Otherwise `switch --no-track -c <branch> origin/main`. Without `--no-track`
    the branch tracks `origin/main` and a plain `git push` goes to `main`.
  - Only `user.name` and `user.email` are copied from the primary's config (a
    clone has no shared config, and `git commit` in the box fails without an
    identity). `push.default` and everything else stay behind;
    `push.autoSetupRemote=true` is set.
  - The primary never gets a new local branch.
- **One owner for what a registered path is: `db_helper`'s `Worktree.classify`**
  returns `clone`, `legacy` or `refuse`. A path is contained when it is a
  direct child of `.sandbox/worktrees` (realpath of its parent) and not a
  symlink. It is `legacy` when the primary's `git worktree list` names it (an
  agent can forge a `.git` file, not that list), and a `clone` when its `.git`
  is a real directory holding `HEAD`. Everything else is refused.
  `get_worktree` classifies before it prints, so attach and recreate need no
  checks of their own and refuse a legacy linked worktree with instructions to
  push, run `cleanup_finished` (or `git worktree remove`) and run
  `init-worktree` again. `cleanup_finished` uses the same classifier, removes a
  clone with no git at all (making every directory owner-writable first, since
  an agent may leave a mode 000 directory), skips a refused path with a message
  and goes on, and runs `git worktree remove --force` and `prune` only for a
  legacy worktree.
- **No host git in a clone.** The clone's `.git/config` and hooks are
  agent-writable, so `core.fsmonitor`, hooks, aliases and filters there would
  run on the Mac. Host scripts never run `git`, `mise`, `bundle` or Zed in a
  clone after it is created; reuse in `init-worktree` and every path in attach,
  recreate and cleanup read files or ask `db_helper`. If git in a clone is
  unavoidable, use `git -c core.fsmonitor=false -c core.hooksPath=/dev/null`
  and treat even that as unsafe (`include.path`, aliases and filters remain).
- **Helpers run from the primary, found structurally.** `init-worktree`,
  `attach-worktree`, `recreate-worktree` and `sandbox-network` check, before any
  git call, that the script's root has a `.git` directory and is not under
  `.sandbox/worktrees/`. This only catches accidental use: an agent can delete
  the check from its clone's copy. The control is that the user runs the
  primary's copy: by default `init-worktree` execs the primary's
  `attach-worktree` itself; with `--zed` it prints the attach line
  (`cd <primary> && .sandbox/bin/attach-worktree <id>`, from a terminal outside
  the clone's Zed window).
- **Host files only on a fresh clone, and a fresh clone is not trusted when
  its branch already exists.** `install_sandbox_files`,
  `configure_worktree_ruby` and `zed -n <clone>` run only when the clone is
  new, and the last two only with `--zed`. On reuse `init-worktree` writes and
  opens nothing; it prints the clone path and attaches (with `--zed`, prints
  the attach line). But when the branch already exists (on GitHub, or
  a legacy local one seeded from the primary) the fresh clone's checked-out
  files are agent-authored and may contain symlinks. Before each write the
  script checks that no existing component of the destination, from the clone
  down, is a symlink (dangling ones included); otherwise it prints a refusal
  and skips that write, so nothing lands outside the clone. The Ruby version
  check runs `mise exec --cd <primary>`, never in the clone. The `.zed/`
  exclude goes into the clone's own `.git/info/exclude`. A clone that fails
  partway through creation is removed (it was made by this run, before any
  agent), so the retry starts clean.
- **The copied dev database is scrubbed (GH #268).** `RAILS_MASTER_KEY` is in
  the 1Password Environment, so an agent can decrypt anything encrypted in its
  copy of `storage/development.sqlite3`. `install_sandbox_files` copies each
  entry in a private, mode-700 `mktemp -d` staging directory under `$TMPDIR`,
  outside the clone (so an interrupted run never leaves an unscrubbed copy in
  the clone), runs `db_helper scrub_database` on every `*.sqlite3` in it (`DELETE` from the
  tables listed in `.sandbox/scrubbed_tables`, then `VACUUM`, which drops
  overwritten and deleted rows from the file), checks that no `-wal` or `-shm`
  is left, and only then moves it into place. On any failure the database is
  removed from the clone with a warning and init still succeeds, so an
  interrupted or failed scrub never leaves a decryptable token at the final
  path. The staging directory is removed on exit and on TERM, HUP and INT. A
  symlinked source entry is refused with a warning, and a symlinked `*.sqlite3`
  inside a copied directory is dropped from the copy with one: the scrub never
  follows a link, which would empty the primary's real tables. `spec/db/scrubbed_tables_spec.rb` fails when a table with encrypted
  attributes is neither listed nor allowlisted. `email_connectors` stays
  decryptable: agents already receive the Yahoo password anyway.
- **Per-box Claude home.** `<container>-home` replaces the shared
  `pipelines-<profile>-home`; `recreate-worktree` and `cleanup_finished` remove
  it, so session history is wiped with the box. Each start seeds it from the
  image (skills, `rtk init`) and, when missing, writes
  `$CLAUDE_CONFIG_DIR/.claude.json` with `hasCompletedOnboarding: true`
  (`seed_claude_home`). `SANDBOX_AGENT_HOME_VOLUME` is gone from both
  `profile.env` files.
- **No shared pnpm store.** The store sits inside the box's `node_modules`
  volume (`node_modules/.pnpm-store`, set by `--store-dir` and by an exported
  `npm_config_store_dir` and `pnpm_config_store_dir` in `session-common.sh`), so it goes with the box's dependency volumes.
- **`db_helper` names the per-box volumes** (`bundle`, `node-modules`, `home`;
  `get_worktree <id> --volumes=<profile>`). attach mounts them, recreate removes
  exactly them, and `cleanup_finished` removes them plus the older unsuffixed
  and `-amd64`-less names.
- **Agent privileges** (`SandboxNetwork.agent_args`, part of the agent
  fingerprint): `--cap-drop ALL --cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID`,
  `--pids-limit 2048`, `no-new-privileges`. `run_agent` refuses
  `--cap-add`, `--cap-drop`, `--privileged`, `--security-opt`, `--pids-limit`,
  `--network`, `--net`, `--userns` and `--device` from callers, in both
  `--flag value` and `--flag=value` form. [ADR 0004](0004-credential-injection-at-the-gateway.md)
  extends this to `--env`/`-e` (any spelling) for a phantom, `OP_*` or `*` name,
  `--env-host`, `--env-file`, `--env-merge` and `--secret` with `type=env`. A further `--cap-add` needs a live
  failure that justifies it and is recorded here. Chromium system specs that
  fail in the box are fixed there, not with `SYS_ADMIN`. apt needs
  SETUID/SETGID to drop to its `_apt` user, so each profile image sets
  `APT::Sandbox::User "root"` instead of adding them back.

## Consequences

- Migration: no in-place migration. attach and recreate refuse a legacy linked
  worktree. Push its branch, run `cleanup_finished` or `git worktree remove`,
  then `init-worktree <issue>`. Push the four existing legacy worktrees'
  branches first: `launch_config_tag` includes the checksum of
  `attach-worktree`, so running boxes are replaced on their next attach.
  After re-running `init-worktree` for a migrated legacy worktree, run
  `recreate-worktree <id>`: old `node_modules` volumes record
  `storeDir=/pnpm/store` and are expected to fail with
  `ERR_PNPM_UNEXPECTED_STORE`; confirm in the live run.
- Old shared volumes are removed by hand once, when no box uses them:
  `podman volume rm pipelines-claude-matt-home pipelines-claude-omcc-home pipelines-sandbox-pnpm-store`.
- `cleanup_finished` removes a clone with its unpushed local commits. It prints
  a warning naming the branch when `refs/heads/<b>` differs from
  `refs/remotes/origin/<b>` (read from ref files and `packed-refs`, no git),
  because closing an issue auto-finishes its box.
- `recreate-worktree` wipes the Claude history with the box's home.
- In the container, `git commit`, `fetch`, `push` and `gh pr create` work as
  before; `echo x > .git/hooks/pre-commit` and `git config core.hooksPath` now
  succeed but change only the clone.

## Accepted risks and limitations

Amendment (PR #383): Zed is opt-in. Without `--zed`, `init-worktree` opens no
Zed window and writes no `.zed/`, so Findings 1 and 2 below apply only to
`init-worktree --zed`.

- **Finding 1 is narrowed, not closed.** `init-worktree` opens `zed -n <clone>`
  and the window stays open for the session. Zed's git integration (status
  refresh, git panel, commit) runs git on the Mac with the clone's
  agent-writable `.git/config`, so a planted `core.fsmonitor` can run on the
  host with no user action while the window is open. The primary's `.git`, its
  refs, `policy.json` and `sandbox_network.rb` are out of reach; the clone's
  own config is not. Verification below records whether the canary fires.
- **Finding 2 stays open.** Zed also runs the clone's `.zed/settings.json`,
  `.zed/ruby-shell`, tasks and language servers, and `bin/*` is
  agent-writable. Opening the Agent Panel terminal in the clone window runs
  `.zed/ruby-shell`. Hence attach runs from a terminal outside that window.
- **Accepted risk: an agent-added `mise.toml`.** mise executes `exec()`
  templates from an untrusted `mise.toml` while evaluating the directory, and
  silently trusts it. This host's mise trusted-configs also cover the home
  directory and the primary. Vectors: Zed's `.zed/ruby-shell`
  (`mise exec --cd "$(pwd -P)"`) and a `mise activate` shell entering a clone.
  `init-worktree` itself never runs mise in a clone.
- Clones stay inside the primary's tree. Nested `.git` directories now hold
  agent config: if the user expands a clone in Zed on the primary, Zed runs git
  there with it. Mitigation, a manual host step: add `.sandbox/worktrees` to
  the user-level Zed `file_scan_exclusions`. The primary's own checks do not
  walk it (`.sandbox/.gitignore`, RuboCop's exclude, explicit scopes for
  Steep, Rigor, ESLint, Prettier and RSpec).
- The user running git, or a shell with git-prompt or direnv hooks, inside a
  clone has the same effect. Don't. Likewise don't `cd` into a clone in a
  mise-activated shell.
- Still in force from ADR 0002: a rootful VM with `/Users` mounted, root in the
  container, one rootful podman machine. A rootless machine conflicts with
  `ensure_rootful!` and the nft firewall and is a follow-up.
- The primary-checkout check only catches accidental use.

## Verification

2026-12-03, rootful `podman-machine-default` (applehv, Podman 5.5.2),
`claude-matt` image built from `bb623b62`:

- `sandbox_box_integration.rb`: all 7 checks pass. The primary's `.git` is not
  mounted. Hooks and config planted in the clone leave the primary unchanged.
  CapEff is `000000000000001b`. `pids.max` is 2048. Box homes are isolated
  and wiped on recreate. example.com is refused with 403. A plain `git push`
  creates the branch and leaves `main` alone.
- A fresh home gets `{"hasCompletedOnboarding":true}`, and an existing
  `.claude.json` is kept.
- `pnpm config get store-dir` is `<workspace>/node_modules/.pnpm-store`.
  `pnpm add` uses that store.
- In a `node_modules` volume from before this ADR, `pnpm install` reports
  "Already up to date", but `pnpm add` fails with `ERR_PNPM_UNEXPECTED_STORE`.
  Migrate with `recreate-worktree`.
- Chromium (`--headless=new --no-sandbox`) renders a page under the four
  capabilities. As root it refuses to start without `--no-sandbox`, whatever
  the capabilities. Cuprite passes that flag only under `CI`; this predates
  this ADR.
- `apt-get update` failed with `setgroups 0 failed - Operation not permitted`.
  It passed with `APT::Sandbox::User=root`, which the images now set. A
  rebuilt `claude-matt` image runs `apt-get update` and `apt-get install`
  with no flag. No further `--cap-add` was needed.

TODO (manual, on the rootful machine):

- `ruby .sandbox/test/integration/sandbox_network_integration.rb <agent-image>`
  passes. It deletes the nft table mid-run, so run it with no other agents up.
- In a recreated box: `bundle install`, `pnpm install`,
  `bundle exec rspec spec/system` with Chromium, and
  `gh pr create --draft`; scratch PR closed and branch deleted. Claude starts
  without the onboarding prompt (keys checked on Claude Code 2.1.303).
- B3 canary: plant a `core.fsmonitor` that touches a marker file on the host in
  a clone while its Zed window is open; record whether it fires.

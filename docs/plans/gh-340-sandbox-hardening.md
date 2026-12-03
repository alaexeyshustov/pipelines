# Plan: harden `.sandbox` (GH #340)

**Status:** planned; open questions 1–7 answered 2026-12-03; architect review (blocking, should-fix, nits) applied 2026-12-03 | **Branch:** `fix/gh-340-harden-sandbox` | Refs #346 (closed)

Scope: findings 1, 2, 4, and the capability and pids parts of finding 5. Finding 1 is **narrowed, not closed**: the primary's `.git`, its refs and the path through it to `policy.json` and `sandbox_network.rb` are closed, but while Zed has a clone open, Zed's git integration runs git on the Mac with the clone's agent-writable `.git/config` (see Residual risk). Finding 3 (egress, fine-grained PAT) is done by #345 / ADR 0002; this change only ticks it and updates the guards README. A rootless podman machine is a follow-up (see Open questions).

`.sandbox/` is outside every `Archspec.rb` glob, and no `.agents/rules/` file covers it (`specs.md` covers only `spec/**`). So each step's "layer" is **none (unscanned toolkit)**.

## Decisions

- **Finding 1, option 1 (user's decision): one standalone clone per sandbox**, with its own `.git` and the GitHub remote, instead of a `git worktree` of the primary. The primary `.git` is never mounted. Branches reach the host only through GitHub.
- **How objects are shared: `git clone --reference-if-able <primary> --dissociate`, not `--shared`** (decided, open question 1). The primary's objects are 23 MB, so copying them per clone is cheap. That removes the read-only mount of `<primary>/.git/objects` and the alternates/`gc` hazard: `--shared` breaks the clone when the primary prunes objects only the clone still references, for example after deleting a branch the clone was seeded from. Doing `repack -a`/dissociate at cleanup doesn't help, because cleanup deletes the clone anyway. Hardlinked local clones (`git clone <path>`, the default) are ruled out: root in the container could rewrite an inode shared with the primary's objects. `--dissociate` runs `repack -a -d` in the fresh clone and leaves no alternates; the only race is a `gc --prune` in the primary during the clone, and retrying the clone is enough.
- **Creating the clone (on the host, while the clone is fresh; trusted only when the branch is new).** Running git in the fresh clone is fine: its config was written only by `clone`, and `upload-pack` runs in the trusted primary.
  1. In the primary, `git fetch origin main`, as today.
  2. `git ls-remote --heads origin <branch>` in the primary.
  3. `git clone --reference-if-able "$primary" --dissociate --no-checkout --no-tags --single-branch --branch main "$origin_url" "$clone"`, then restore the default fetch refspec and `git config --unset remote.origin.tagOpt` (left behind by `--no-tags`). `--no-checkout` followed by `switch` counts as an initial checkout, because there is no index yet.
  4. Choose the branch:
     - Branch on GitHub: `git fetch origin <branch>` and `git switch --track origin/<branch>`. If the primary also has a local `<branch>` with commits not on `origin/<branch>` (`git rev-list --count origin/<branch>..<branch>` in the primary), print a warning that those commits are not in the clone.
     - Branch only local in the primary (legacy): `git fetch "$primary" refs/heads/<branch>:refs/heads/<branch>`, then `git switch <branch>`.
     - Otherwise: `git switch --no-track -c <branch> origin/main`. Without `--no-track`, `branch.autoSetupMerge` makes the branch track `origin/main`; `push.autoSetupRemote` then doesn't apply, and with the primary's `push.default=upstream` a plain `git push` goes to `main` (B2; today's init-worktree:154 has the same hazard).
  5. Copy only `user.name` and `user.email` from the primary's config into the clone's (B1). Linked worktrees inherit them through the shared config; a standalone clone doesn't, the profiles set none, and `git commit` in the box fails with "Author identity unknown". Don't copy `push.default` or anything else. Set `push.autoSetupRemote=true`. The origin URL stays as cloned; there is no host-side `set-url` to https. The container's `insteadOf` rewrite (`session-common.sh:126`) already turns `git@github.com:` into https for the PAT, and it also covers other SSH URLs, so it is the single owner of that rewrite.
  - **The primary never gets a new local branch** (today `git branch "$branch_name" origin/main` runs in the primary).
- **Credentials:** unchanged. `gh auth setup-git` with the PAT, through the gateway (ADR 0002). The comment in `configure_github_https` about "repository config is shared with the host" goes.
- **How the host sees the agent's work:** only through GitHub (`git fetch origin <branch>` or `gh pr checkout` in the primary). Reading clone files with tools that execute nothing is fine. **Host scripts never run `git`, `mise`, `bundle` or Zed inside a clone after it is created.** The clone's `.git/config` and hooks are agent-writable, so `core.fsmonitor`, hooks and aliases there would run on the Mac.
- **One owner for clone classification: `db_helper.rb`'s `Worktree` module.** A single classifier returns `clone`, `legacy` or `refuse`:
  - **Containment:** the path is a direct child of the worktrees directory (`realpath(dirname(path)) == realpath(worktrees_dir)`) and is not a symlink. This replaces today's string-prefix check (`db_helper.rb:641`).
  - **Legacy:** listed by `git worktree list` run in the primary (the existing `registered?`, `db_helper.rb:133`). This is more reliable than "`.git` is a file", which the agent can forge.
  - **Clone:** `.git` is a real directory (not a symlink) containing `HEAD`.
  - Anything else → refuse.
  - `get_worktree` classifies before it prints, so attach and recreate get the checks without duplicating them in bash. `cleanup_finished` uses the same classifier. init-worktree's reuse path calls `db_helper get_worktree <id>` instead of its own file tests.
  - The worktrees directory stays `.sandbox/worktrees` (open question 2), derived from the existing `DB_HELPER_REPO_ROOT` seam (`db_helper.rb:125-131`). No `SANDBOX_WORKTREES_DIR` override and no `worktrees_dir` command.
  - **The branch on reuse comes from the registry only**, never from `git branch` or `.git/HEAD`.
- **Residual risk, accepted and recorded in ADR 0003:** the user running git, a shell with git-prompt/direnv hooks, or Zed inside a clone.
  - **Finding 1 is narrowed, not closed (B3).** init-worktree opens `zed -n <clone>` and that window stays open for the session. Zed's git integration (status refresh, git panel, commit) runs git with the clone's agent-writable `.git/config`, so a planted `core.fsmonitor` runs on the Mac with no user action: the same class of impact as the original finding, now limited to the Zed window. ADR 0003 states this vector remains while Zed opens the clone, and Step 6 checks it live.
  - init-worktree opens Zed on the clone only when the clone is new (open question 3, decided c). Zed runs the clone's agent-writable `.zed/settings.json`, `.zed/ruby-shell`, tasks and language servers, and its git integration reads the clone's `.git/config` (`core.fsmonitor`, hooks). Finding 2 stays open as an accepted risk.
  - The `mise.toml` vector is smaller than first stated: `trusted_config_paths=[]` on this host and the repo tracks no `mise.toml`, so a `mise.toml` the agent adds is untrusted and doesn't run. The real host vectors are `.zed/*`, the clone's `.git/config` through Zed, and the user's zsh prompt and hooks in a clone.
  - Clones stay in `.sandbox/worktrees/<name>` (open question 2, decided). Nothing in the primary's checks walks them, unchanged from today: `.sandbox/worktrees/` is ignored (`.sandbox/.gitignore:1`), RuboCop excludes `.sandbox/**/*` (`.rubocop.yml:16`), and Steep, Rigor, ESLint, Prettier and RSpec are scoped to explicit paths. Nested `CLAUDE.md` files are pre-existing. The new risk is that nested `.git` directories now hold agent config: if the user expands a clone in Zed on the primary, Zed runs git there with that config. Mitigation: add `.sandbox/worktrees` to the user-level Zed `file_scan_exclusions` (manual host step, documented in ADR 0003).
  - attach is run from the primary, from a terminal outside the clone's Zed window.
  - The ADR states the rule "never run git in a clone on the host". If unavoidable, use `git -c core.fsmonitor=false -c core.hooksPath=/dev/null` and treat even that as unsafe, because of `include.path`, aliases and filters.
- **Helpers only from the primary, resolved from paths, not git.** attach:55, recreate:75 and `assert_primary_checkout!` (`sandbox_network.rb:428`) run `git rev-parse` on the script's own root, which is a clone if the clone's copy is invoked. Replace them with a structural check that runs before any git call: the script root has a `.git` directory, and the root is not `*/.sandbox/worktrees/<name>`. A clone's copy can't detect "inside the worktrees directory" from its own `.sandbox/worktrees`, so the check is structural. It only catches accidental use: an agent can delete the check from its clone's copy. The real control is that the user runs the primary's copy, which the printed attach line enforces.
- **Legacy linked worktrees** (detected via `registered?` in the primary): attach and recreate refuse them, with a message to push the branch, run `cleanup_finished` or `git worktree remove`, then `init-worktree <issue>`. `cleanup_finished` still removes them with `git worktree remove --force` from the primary.
- **What the issue's verification means under option 1:** `echo x > .git/hooks/pre-commit` and `git config core.hooksPath /tmp` now *succeed* inside the box, but only change the clone. What gets checked: the primary's `.git` isn't present in the container, and the primary's `.git/config` and `.git/hooks` checksums don't change. The `extensions.worktreeConfig` concern no longer applies, because there's no shared config.
- **Finding 2 (accepted risk, open question 3 decided c):** keep `configure_worktree_ruby` and `zed -n <clone>`, both only in the fresh-clone block, before any agent has written to the clone. `install_sandbox_files` (init-worktree:160) moves into the same fresh-clone-only block: its `[[ ! -e ]]` test, `mkdir -p` and `cp -R` follow symlinks the agent could plant, so on reuse the host could write the dev DB to a path the agent chose. On reuse, init-worktree opens nothing and writes nothing into the clone; it prints the clone path and the attach line. The usage text ("Creates or reopens … and opens it in a new Zed window") is updated to match. The `.zed/` exclude moves from the primary's `info/exclude` to the clone's own `.git/info/exclude`. ADR 0003 records that `.zed/*`, `bin/*` and the clone's `.git/config` are agent-writable and are run by Zed on the host.
- **Review fixes (critique, 2026-12-03):**
  - A fresh clone is not trusted when the branch already exists (GitHub or legacy local): its files are agent-authored. `install_sandbox_files` and `configure_worktree_ruby` refuse to write when any existing component of a destination is a symlink (`clone_path_is_plain`).
  - The Ruby version check runs `mise exec --cd <primary>`, never in the clone (mise runs `exec()` templates from an untrusted `mise.toml` and trusts it silently). The `mise.toml` vector is an accepted risk in ADR 0003.
  - A clone that fails partway is removed by an EXIT trap scoped to clone creation. The branch lookup is `git ls-remote origin refs/heads/<branch>`; an uncomparable primary branch prints "could not compare". attach checksums the primary's `attach-worktree` path and no longer `cd`s into the clone.
  - Second round: `clone_in_progress` is set only after `git clone` succeeds (a pre-existing directory is never removed) and cleared only after `register_clone` succeeds (a failed registration removes the clone). `clone_path_is_plain` also refuses a non-directory parent (a plain `.zed` file). When the `.zed` setup is refused, `zed -n` is not run and a warning tells the user to open Zed manually if they accept the risk. The skip hint for an unremovable clone is `rm -rf <path>` then `db_helper register_worktree --remove=<path>` (container rows are already gone, so cleanup never revisits it). `pnpm_config_store_dir` is exported next to `npm_config_store_dir`; live check: `pnpm config get store-dir` in a box must print the per-box store.
  - `--net` joins the refused hardening flags. `cleanup_finished` rescues `SystemCallError` when removing a clone: it warns, keeps the `worktrees` row and continues. `make_removable` uses a no-follow chmod. `npm_config_store_dir` is exported next to the explicit `--store-dir` flags.
- **Printed instructions:** init-worktree (usage at :11-12, final line at :175) and recreate-worktree (:232-233) print `cd <primary> && .sandbox/bin/attach-worktree <id>`, to run from a terminal outside the clone's Zed window. Opening the Agent Panel terminal in the clone window runs the agent-writable `.zed/ruby-shell`.
- **Finding 4:**
  - Per-box Claude home volume `${container_name}-home`, removed by `recreate-worktree` and `cleanup_finished`. A read-only shared home doesn't work, because Claude Code writes to `CLAUDE_CONFIG_DIR`.
  - Seeded on every start from the image: skills (already), `rtk init` (already), plus a minimal `.claude.json` onboarding seed. Its keys must be checked on Claude Code 2.1.303 in a live box.
  - **No pnpm store volume.** Drop the shared `pipelines-sandbox-pnpm-store` mount (attach:142, :328). The store sits on a different volume from `node_modules`, so pnpm can't hardlink between them and the store is only a cache; pnpm's store index can be rewritten together with its files, so a poisoned package survives today. Point pnpm's `store-dir` inside the per-box `node_modules` volume (check where it is set today: image env or `.npmrc`), so it is removed with the box's dependency volumes and needs no new name.
  - **`db_helper` owns the per-box volume names** (`node_modules`, bundle, home). attach, recreate and `cleanup_finished` read them from it (e.g. `db_helper box_volumes <container>`), so a poisoned home can't survive `recreate` because of a drifted name. `DEPENDENCY_VOLUME_SUFFIX` (`db_helper.rb:496`) is replaced by that list.
  - `SANDBOX_AGENT_HOME_VOLUME` leaves both `profile.env` files. The old shared volumes are removed by hand once.
- **Finding 5:**
  - In `SandboxNetwork.agent_args` (the owner of agent hardening; part of the agent fingerprint), replace `--cap-drop NET_ADMIN --cap-drop NET_RAW` with `--cap-drop ALL --cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID`. The latter two are likely needed to write files the Mac user owns on the virtiofs bind. Any further `--cap-add` needs a live failure that justifies it.
  - Add `--pids-limit 2048` (podman's usual default, made explicit). `no-new-privileges` is already there.
  - **`agent_args` becomes the only owner:** `run_agent` appends caller arguments after `agent_args` (`sandbox_network.rb:455`), so today a caller could add `--cap-add SYS_ADMIN` or `--privileged`. `run_agent` refuses `--cap-add`, `--cap-drop`, `--privileged`, `--security-opt`, `--pids-limit`, `--network`, `--userns` and `--device` (both `--flag value` and `--flag=value`) from callers, the same way it refuses `--name` (line 445).
  - Chromium passes `no-sandbox` only under CI (`spec/support/system.rb:11`). If system specs fail in the box, fix them there, not with a `SYS_ADMIN` cap-add.
  - Rootless machine: out of scope (open question 6).
- **ADR:** new `0003`, which **amends** 0001 and 0002 (0001 has no threat-model section to supersede). Both get an "Amended by 0003" status note. The sections it changes: 0001's mechanism ("one Git worktree per issue") and helper-resolution bullets; 0002's Hardening (0002:58), "helper runs from primary" (0002:83-85) and the #346 limitation (0002:106-108). Plus updates to the guards README and `sandbox-network.md`.

## Steps

### 1. Clone classifier, registry and cleanup (`db_helper`)
- Files: `.sandbox/bin/db_helper.rb`, `.sandbox/test/db_helper_test.rb` (`DbHelperCleanupFinishedTest`, `get_worktree` tests), `.sandbox/test/support/git`. Layer: none.
- Changes:
  - The `Worktree` classifier from Decisions (containment by realpath of the parent, `registered?` for legacy, `.git` directory with `HEAD` for clone). `get_worktree` classifies before printing.
  - The per-box volume list (`box_volumes`), replacing `DEPENDENCY_VOLUME_SUFFIX`.
  - `cleanup_worktree`:
    - clone → make every directory in it owner-writable (`chmod -R u+rwx`, without following symlinks), then `FileUtils.remove_entry_secure`, with no git. `remove_entry_secure` falls back to `remove_entry` because the parent isn't world-writable, and a mode-000 directory the agent planted would otherwise abort cleanup halfway;
    - legacy → `git worktree remove --force` in the primary, then `prune`. Run `prune` only when a legacy worktree was removed (today `Worktree.prune` runs unconditionally, `db_helper.rb:523`);
    - refuse → skip with a message.
  - Unpushed commits are removed with the clone (open question 4, decided a). Before removing, compare `refs/heads/<b>` with `refs/remotes/origin/<b>` by reading loose ref files and `packed-refs` (no git) and print a warning when they differ. Closing an issue auto-finishes its box (`db_helper.rb:556`), so otherwise the loss is silent.
  - Output: "Its branch lives on GitHub" instead of "Its Git branch was retained".
  - `.sandbox/test/support/git` (already passes through to `/usr/bin/git`) becomes a logging shim: it appends `pwd -P` and argv to a log. Add the same shims for `mise`, `bundle` and `zed` (keep the mise stub: `configure_worktree_ruby` still calls mise).
- Red first:
  - `test_cleanup_finished_removes_a_clone_without_running_git_in_it`: the shim log has no entry whose cwd, `-C` or `--cd` target is the clone.
  - `test_cleanup_finished_still_removes_a_legacy_linked_worktree`.
  - `test_cleanup_finished_refuses_a_symlinked_or_outside_or_nested_clone`.
  - `test_cleanup_finished_removes_a_clone_with_a_mode_000_directory`.
  - `test_cleanup_finished_warns_about_unpushed_commits`.
  - `test_cleanup_finished_removes_the_per_box_home_volume`.
  - `test_get_worktree_refuses_a_forged_legacy_or_symlinked_path`.
  - Update `kept` in `..._removes_the_dependency_volumes...`: the old shared volumes stay untouched.
- Acceptance: the `.sandbox` test loop passes; a finished clone directory is gone; `podman volume rm` was logged for `-home`.

### 2. `init-worktree` creates clones; host files only on a fresh clone (findings 1 and 2)
- Files: `.sandbox/bin/init-worktree`, `.sandbox/test/init_worktree_test.rb`, `.sandbox/test/support/{zed,mise}`. Layer: none.
- Changes: the clone sequence from Decisions. Resolve the primary from the script's location, not from cwd (line 40 runs `git rev-parse` in cwd). Reuse path: `db_helper get_worktree <id>` (classifier and registry branch), nothing else. The fresh-clone-only block holds `install_sandbox_files`, `configure_worktree_ruby` and `zed -n`; write the `.zed/` exclude to the clone's `.git/info/exclude`. New usage text and printed attach line (Decisions, "Printed instructions").
- Red first:
  - `test_creates_a_standalone_clone_not_a_linked_worktree`: `.git` is a directory; no `objects/info/alternates`; `git worktree list` in the primary shows only the primary.
  - `test_clone_origin_is_the_primarys_remote_and_primary_gets_no_new_branch`.
  - `test_clone_has_no_tagopt_left`.
  - `test_existing_remote_branch_is_tracked`.
  - `test_warns_when_the_primarys_local_branch_is_ahead_of_the_remote`.
  - `test_legacy_local_branch_is_seeded_from_the_primary_and_checked_out`.
  - `test_commit_and_push_from_the_clone_reach_origin`: the test plays the container with no system config, a global config with `user.useConfigOnly=true`, and no identity in the environment; a plain `git push` must create `origin/<b>` and leave `origin/main` unchanged; the commit's author is the primary's identity. The fixture primary has local `user.name`, `user.email` and `push.default=upstream`, like the real one. (Red today: the plain push updates `main`.)
  - `test_clone_copies_only_the_commit_identity_from_the_primary`: `user.name`/`user.email` match the primary; `push.default` is unset.
  - `test_new_branch_does_not_track_main`: `branch.<b>.merge` and `branch.<b>.remote` are unset.
  - `test_hooks_and_config_planted_in_the_clone_leave_the_primary_untouched`: plant `hooks/pre-commit`, `core.hooksPath`, `core.fsmonitor`, `alias.*`, `filter.x.clean` in the clone; the primary's `.git/config` and `hooks/` sha256 are unchanged, and committing in the primary doesn't run them.
  - `test_zed_exclude_is_written_to_the_clone_not_the_primary`.
  - `test_reuse_runs_nothing_in_the_clone_and_writes_nothing_into_it`: shim log has no git/mise/bundle/zed entry targeting the clone (cwd, `-C`, `--cd`, path argument); a symlink planted where `install_sandbox_files` writes is not followed.
  - `test_prints_attach_from_the_primary`.
  - Keep both existing `.worktreeinclude` tests.
- Acceptance: all `init_worktree_test.rb` tests pass; a manual `init-worktree <n>` leaves no new ref in the primary (`git show-ref` diff is empty).

### 3. `attach-worktree` / `recreate-worktree`: no `.git` mount, no host git in clones
- Files: `.sandbox/bin/attach-worktree`, `.sandbox/bin/recreate-worktree`, `.sandbox/bin/sandbox_network.rb` (`assert_primary_checkout!`), `.sandbox/profiles/lib/session-common.sh` (comment only), `.sandbox/docs/adr/0002-egress-gateway-nono-vm-firewall.md` (the #346 limitation), `.sandbox/test/db_helper_test.rb` (`DbHelperAttachTest`, recreate tests), `.sandbox/test/sandbox_network_test.rb`. Layer: none.
- Changes:
  - Delete lines 90–100 and the mount on line 325. The replacement comment says why the clone is still mounted at its host path (Claude Code's project paths), now that the gitdir back-pointer reason is gone.
  - Replace `git -C "$repo_root" rev-parse --is-inside-work-tree` (attach:86, recreate:109) with `db_helper get_worktree` (the classifier).
  - Replace the git-based primary resolution (attach:55, recreate:75, `sandbox_network.rb:428`) with the structural check from Decisions.
  - `invocation_repo_root` uses only paths (no git when cwd is a clone).
  - recreate-worktree's printed attach line (:232-233) uses the primary.
  - Update ADR 0002's #346 limitation here, together with the mount removal.
  - Attach test fixtures go under the existing `sandbox_worktree_path` (`db_helper_test.rb:41`) with `DB_HELPER_REPO_ROOT`; Ruby tests on temp directories need no doubles.
- Red first:
  - `test_attach_mounts_nothing_of_the_primary_checkout`: no `--mount` source under the primary root or any `.git`, except the clone directory itself (and its own `.git` inside that mount). The fixture primary must contain the fixture clone, so the assertion doesn't pass trivially.
  - `test_attach_refuses_a_legacy_linked_worktree`.
  - `test_attach_and_recreate_run_nothing_inside_the_clone`: shim log, as in Step 2.
  - `test_sandbox_network_refuses_to_run_from_a_clone`.
  - Adapt `test_attach_mounts_the_worktree_at_its_host_path` to the fixture clone.
- Acceptance: tests pass; `podman run` args (stub log) contain exactly the clone bind, volumes, CA and auth. A live box: `git commit`, `git fetch`, `git push`, and `gh pr create --draft` work.
- **Before this lands:** `launch_config_tag` includes the cksum of `attach-worktree` itself (attach:224), so Steps 3 and 4 replace running boxes too. Push the branches of the four legacy worktrees (gh-191, gh-231, gh-260-…, pr316-merge) first.

### 4. Per-box Claude home; no shared pnpm store (finding 4)
- Files: `attach-worktree`, `recreate-worktree` (usage text, removals, "preserved" line), `db_helper.rb` (`box_volumes`), `.sandbox/profiles/{claude-matt,claude-omcc}/profile.env`, `.sandbox/profiles/lib/session-common.sh` (`seed_claude_home`), both `claude-session` files, wherever pnpm's `store-dir` is set, `db_helper_test.rb`, `session_common_test.rb`. Layer: none.
- Red first:
  - `test_attach_mounts_a_per_box_claude_home_and_no_pnpm_store`: `src=${container}-home,dst=/root/.claude`; no `/pnpm/store` mount, no `pipelines-<profile>-home` and no `pipelines-sandbox-pnpm-store`.
  - `test_recreate_removes_exactly_the_volumes_attach_mounts`: recreate's `--dry-run` removal list equals the per-box volumes in attach's mounts (both from `box_volumes`).
  - `test_seed_claude_home_writes_the_onboarding_seed_only_when_missing`.
- Acceptance: tests pass. Live: a file planted in box A's `/root/.claude/hooks/` is missing in box B and after `recreate-worktree` of A. A fresh box starts Claude without an interactive onboarding prompt. `pnpm install` works with the store inside the `node_modules` volume.

### 5. Capabilities, pids limit, caller-flag refusal (finding 5)
- Independent of Steps 1–4; may land first.
- Files: `.sandbox/bin/sandbox_network.rb` (`agent_args`, `run_agent`), `.sandbox/test/sandbox_network_test.rb` (lines 532–545 and 890–905), `.sandbox/test/db_helper_test.rb` (line 552). Layer: none.
- Red first:
  - Change `test_agent_args_carry_the_network_hardening_and_proxy_environment` and `test_attach_launches_through_the_gateway` to expect `--cap-drop ALL`, the exact `--cap-add` list and `--pids-limit 2048`.
  - `test_agent_args_add_back_only_the_listed_capabilities`.
  - `test_run_agent_refuses_hardening_flags_from_callers`: each of `--cap-add`, `--cap-drop`, `--privileged`, `--security-opt`, `--pids-limit`, `--network`, `--userns`, `--device`, in both spellings.
- Acceptance: tests pass. Live box: `grep CapEff /proc/self/status` matches the mask of the four caps; `cat /sys/fs/cgroup/pids.max` = 2048; `bundle install`, `pnpm install`, `bundle exec rspec spec/system` (Chromium) and `git commit` pass. Any extra cap-add is recorded with the failure that needed it.

### 6. ADR 0003, doc updates, live verification
- Files:
  - new `.sandbox/docs/adr/0003-agent-clones-and-per-box-state.md` ("Amends 0001 and 0002"): context = #340 and #346 findings; decision = clone mechanism (`--reference --dissociate`), one classifier in `db_helper`, no host git in clones, clones in `.sandbox/worktrees`, per-box home, no shared pnpm store, caps/pids, `run_agent` caller-flag refusal; consequences = migration, old volumes to delete, cleanup loses unpushed local commits (with a warning); accepted risks = finding 1 narrowed, not closed: Zed opens a fresh clone and later runs its agent-writable `.zed/*` and `.git/config` (the `core.fsmonitor` vector remains while the window is open), host tools on the primary can discover nested clones (mitigated by Zed `file_scan_exclusions`), the user's shell prompt in a clone; limitations = rootful VM with `/Users` mounted, root in the container, the primary check only catches accidental use, "don't run git in a clone";
  - ADR 0001: status note "Amended by 0003"; fix the "one Git worktree per issue", "Helpers always resolve the primary through the Git common directory" and Usage lines;
  - ADR 0002: status note "Amended by 0003"; update the Hardening bullet (0002:58) and "helper runs from primary" (0002:83-85); the #346 limitation is done in Step 3;
  - `.sandbox/profiles/lib/claude/README.md` Limits: `curl` with `GH_TOKEN` is now limited by the gateway policy and the PAT scope; git aliases and config affect only the box's clone; keep every term `claude_guard_settings_test.rb` asserts, including `worktree remove --force`;
  - `.sandbox/docs/sandbox-network.md` (line 179 "not a worktree" → "not a clone");
  - the `recreate-worktree` usage text;
  - new manual `.sandbox/test/integration/sandbox_box_integration.rb`, following `sandbox_network_integration.rb`.
- The integration script checks, in a disposable box on a real clone:
  - the primary's `.git` is missing in the container;
  - the primary's `.git/config` and hooks checksums are unchanged after planting hooks and config in the clone;
  - the CapEff mask and `pids.max`;
  - home isolation between two boxes;
  - `curl https://example.com` gets a 403;
  - commit and push of a scratch branch with a plain `git push`.
- Live check for B3, recorded in ADR 0003: plant a `core.fsmonitor` canary (touches a marker file on the host) in a clone while its Zed window is open, and record whether it fires.
- Red first: none (docs plus a manual script). `claude_guard_settings_test.rb` must stay green.
- Acceptance: the ADR's Verification section records a dated live run: integration script PASS; `bundle`, `pnpm`, rspec with Chromium, `gh pr create --draft` in a recreated box; scratch PR closed and branch deleted. Tick #340's checkboxes, and tick the egress item as done in #345. Reword #340's "Mounts (closes 1–2)" checkbox to "Mounts (contains the primary `.git`; narrows 1, 2 accepted)".

## Checks

- `for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done` (from the primary checkout)
- `bash -n` on `init-worktree`, `attach-worktree`, `recreate-worktree`, `profiles/lib/session-common.sh` and both `claude-session` files
- Manual: `ruby .sandbox/test/integration/sandbox_box_integration.rb <agent-image>` and `ruby .sandbox/test/integration/sandbox_network_integration.rb <agent-image>` on the rootful machine
- Manual, once, before the first attach on the new code:
  - push the four legacy worktrees' branches (before Step 3);
  - re-audit the primary's `.git`: `git config --local --list`, non-sample files in `.git/hooks`, `.git/worktrees/*/config.worktree` (clean on 2026-12-03);
  - add `.sandbox/worktrees` to the user-level Zed `file_scan_exclusions`;
  - `podman volume rm pipelines-claude-matt-home pipelines-claude-omcc-home pipelines-sandbox-pnpm-store` once no box uses them.
- Not affected: rspec, rubocop (`.sandbox/**/*` is excluded), archspec, steep/rbs/rigor, brakeman/bundle-audit, pnpm lint. No `archspec reflect`: no models, config or Gemfile change.

## Suggested commits

Each commit leaves the toolkit working: after commit 2, the old attach mounts the clone's own `.git` as its "common dir", which is redundant but works. Commit 5 is independent and may go first.

1. Classify and remove sandbox clones without git in `db_helper` (GH #340) (Step 1)
2. Create sandbox clones instead of linked worktrees (GH #340) (Step 2)
3. Stop mounting the primary `.git` into agents (GH #340) (Step 3)
4. Give each sandbox its own Claude home and drop the shared pnpm store (GH #340) (Step 4)
5. Drop all capabilities, cap pids and refuse caller hardening flags for agents (GH #340) (Step 5)
6. Add ADR 0003 and record the live verification (GH #340) (Step 6)

## Requirement → step

| Requirement (#340 / #346) | Step |
|---|---|
| Contain the `.git` common directory (option 1): the agent can't change the primary's git config, hooks or refs; the clone's own config still reaches the host through Zed (narrowed, accepted) | 2, 3, 6 |
| Commit, fetch and push still work (identity copied, plain push creates the issue branch, never `main`); `cleanup_finished` still removes worktrees | 1, 2, 3, 6 |
| Stop writing `.zed/ruby-shell`; other host-run files (`mise.toml`, `bin/*`, hooks) | Accepted risk in ADR 0003 (open question 3, decided c); host writes only on a fresh clone (2) |
| `extensions.worktreeConfig` stays off | Moot under option 1 (Decisions) |
| `--cap-drop ALL` + adds, `no-new-privileges`, `--pids-limit` | 5 (`no-new-privileges` already present) |
| Rootless podman machine | Follow-up (open question 6) |
| Fine-grained `GH_TOKEN`, egress proxy, `curl example.com` fails | Done in #345; re-checked in 6 |
| Per-worktree Claude home; planted hook absent in the next box | 4, 6 |
| Shared pnpm store survives `recreate-worktree` | 4 (store moved into the per-box `node_modules` volume) |
| A `.sandbox/test` test covers the mechanism | 1, 2, 3 |
| ADR describing the `.git` mechanism; guards README | 3, 6 |
| `bundle`, `pnpm`, rspec with Chromium, `gh pr create` in a recreated box | 5, 6 |

## Open questions (decided 2026-12-03)

1. **Object sharing:** `--reference --dissociate` (copy per clone).
2. **Clone location:** keep `.sandbox/worktrees/<name>`; nested-repo discovery is an accepted risk.
3. **Zed:** keep `zed -n <clone>` and `configure_worktree_ruby` on a fresh clone; record the risk in ADR 0003. Finding 2 stays open.
4. **Unpushed commits at cleanup:** removed with the clone, with a warning.
5. **Claude history on recreate:** wiped with the per-box home (default).
6. **Rootless podman machine:** follow-up issue (default); conflicts with ADR 0002's `ensure_rootful!` and nft firewall.
7. **Migration of existing sandboxes:** no in-place migration (default). attach refuses legacy linked worktrees; push, `cleanup_finished` or `git worktree remove`, then `init-worktree` again.

## Architect blocking findings (applied 2026-12-03)

- **B1. Commit identity:** copy only `user.name`/`user.email` into the clone (Decisions, clone step 5; Step 2 tests).
- **B2. Upstream points at `main`:** `git switch --no-track -c` (Decisions, clone step 4; Step 2 tests). The push test reproduces today's hazard: a plain push from a sandbox updates `main`.
- **B3. Finding 1 narrowed, not closed:** Scope, Residual risk, ADR 0003, requirement table, #340 checkbox wording, Step 6 live canary.

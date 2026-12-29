#!/usr/bin/env bash

set -euo pipefail

# Refuse to start without the gateway's CA and proxy rather than run a box
# that cannot reach anything; the env overrides exist for tests. The trust
# variables (SSL_CERT_FILE, NODE_EXTRA_CA_CERTS, ...) are fixed in the image's
# ENV, so only the certificate itself is installed here, once per box start.
configure_sandbox_ca() {
  local ca_cert="${SANDBOX_CA_CERT:-/run/sandbox-ca.crt}"
  local ca_store="${SANDBOX_CA_STORE:-/usr/local/share/ca-certificates}"

  if [[ ! -f "$ca_cert" ]]; then
    printf 'Egress CA certificate not found at %s.\n' "$ca_cert" >&2
    printf 'wt-init mounts it at /run/sandbox-ca.crt; start the sandbox with .sandbox/bin/wt-init, which routes it through the egress gateway.\n' >&2
    exit 1
  fi
  if [[ -z "${HTTPS_PROXY:-}" ]]; then
    printf 'HTTPS_PROXY is not set; the egress gateway proxy is missing.\n' >&2
    printf 'Start the sandbox with .sandbox/bin/wt-init.\n' >&2
    exit 1
  fi

  cp "$ca_cert" "$ca_store/pipelines-sandbox.crt"
  update-ca-certificates >/dev/null
}

# Missing files are skipped. Written with `continue` rather than
# `[[ -f ]] && ...`: a false test as the loop's last command would fail the
# pipeline under pipefail and silently abort the session under set -e.
dependency_fingerprint() {
  local file
  for file in "$@"; do
    [[ -f "$file" ]] || continue
    sha256sum "$file"
  done | sha256sum | awk '{print $1}'
}

install_bundle_dependencies() {
  local marker_path="/bundle/.pipelines-gemfile-lock.sha256"
  local fingerprint
  fingerprint="$(dependency_fingerprint Gemfile Gemfile.lock .bundle/config)"

  if [[ -f "$marker_path" && "$(<"$marker_path")" == "$fingerprint" ]] && bundle check >/dev/null; then
    printf 'Using cached Ruby gems\n'
    return
  fi

  bundle install --jobs 4 --retry 3
  # Only a cache hint: without it the next start just runs bundle install again.
  { printf '%s\n' "$fingerprint" > "$marker_path"; } 2>/dev/null \
    || printf 'Could not write %s; gems are re-checked on the next setup.\n' "$marker_path" >&2
}

# The store is baked into the image (ENV npm_config_store_dir points pnpm at it),
# so an install normally needs no network.
pnpm_store_dir() {
  printf '/opt/pnpm-store'
}

install_pnpm_dependencies() {
  local marker_path="node_modules/.pipelines-pnpm-lock.sha256"
  local fingerprint
  fingerprint="$(dependency_fingerprint package.json pnpm-lock.yaml .npmrc)"

  if [[ -d node_modules && -f "$marker_path" && "$(<"$marker_path")" == "$fingerprint" ]]; then
    printf 'Using cached Node dependencies\n'
    return
  fi

  # The image's store first; the network only for what it lacks (a lockfile
  # that moved on since the image was built).
  local install_log="/tmp/pnpm-install.log"
  if pnpm install --offline --frozen-lockfile --fetch-retries 0 >"$install_log" 2>&1 \
    || pnpm install --frozen-lockfile --fetch-retries 0 >"$install_log" 2>&1; then
    printf '%s\n' "$fingerprint" > "$marker_path"
    return
  fi

  cat "$install_log" >&2
  if grep -q 'ERR_PNPM_TARBALL_INTEGRITY' "$install_log"; then
    # A package was republished at the same version. Clear the stale registry
    # metadata before recording the checksum currently served by the registry.
    printf 'Pruning stale pnpm metadata and refreshing pnpm-lock.yaml\n' >&2
    pnpm store prune
    pnpm install --lockfile-only --ignore-scripts --no-frozen-lockfile --update-checksums --fetch-retries 0
  elif grep -q 'ERR_PNPM_OUTDATED_LOCKFILE' "$install_log"; then
    printf 'Refreshing pnpm-lock.yaml to match package.json\n' >&2
    pnpm install --lockfile-only --ignore-scripts --no-frozen-lockfile --fetch-retries 0
  else
    return 1
  fi

  fingerprint="$(dependency_fingerprint package.json pnpm-lock.yaml .npmrc)"
  pnpm install --frozen-lockfile --fetch-retries 0
  printf '%s\n' "$fingerprint" > "$marker_path"
}

# Steep needs the RBS collection, which is gitignored and so missing from a
# fresh worktree. Install it here rather than letting the pre-commit hook's
# steep run fetch it mid-commit.
install_rbs_collection() {
  bundle exec rbs collection install --frozen
}

# Ensure Husky hooks (prepare-commit-msg, commit-msg, pre-commit) stay wired to
# this clone's relative .husky/_ directory even when node_modules is cached and
# `pnpm install` does not re-run `prepare: husky`.
configure_git_hooks() {
  [[ -d .husky ]] || return 0
  if [[ -x node_modules/.bin/husky ]]; then
    node_modules/.bin/husky >/dev/null
  fi
  if [[ -d .husky/_ ]]; then
    git config --local core.hooksPath .husky/_
  fi
}

# The container has no SSH key, so the SSH remote (git@github.com:...) cannot
# fetch or push. Rewrite it to HTTPS. GH_TOKEN is a phantom here; the egress
# gateway swaps in the real token for this repository's git paths.
# Global (container-only) config; the rewrite covers every SSH remote URL the
# clone was made with, so it is the single owner of it.
configure_github_https() {
  if [[ -z "${GH_TOKEN:-}" ]]; then
    printf 'No GH_TOKEN; git cannot reach GitHub from this sandbox.\n' >&2
    return 0
  fi

  gh auth setup-git --hostname github.com
  git config --global url."https://github.com/".insteadOf git@github.com:
}

# Best-effort: rtk init is idempotent and a failure only costs token savings.
configure_rtk() {
  # rtk does not create the directory itself.
  mkdir -p "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  rtk init -g --auto-patch --no-trust-filters >/dev/null \
    || printf 'rtk init failed; continuing without the rtk hook.\n' >&2
}

# Each box has its own home volume, and Claude Code needs .claude.json to skip
# its interactive onboarding. Written only when missing, so the box's own
# history and trust decisions are never overwritten.
seed_claude_home() {
  local config_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  local seed="$config_dir/.claude.json"

  mkdir -p "$config_dir"
  [[ -e "$seed" ]] || printf '{"hasCompletedOnboarding":true}\n' > "$seed"
}

load_claude_auth() {
  if [[ ! -f /run/host-claude/oauth-token ]]; then
    printf 'Host Claude Code authentication is unavailable in this container.\n' >&2
    printf 'Run "claude setup-token" on the host and save it to ~/.claude-container/oauth-token.\n' >&2
    exit 1
  fi
  export CLAUDE_CODE_OAUTH_TOKEN
  CLAUDE_CODE_OAUTH_TOKEN="$(< /run/host-claude/oauth-token)"

  # Claude Code refuses --dangerously-skip-permissions as root unless it
  # detects a sandbox. This container IS the sandbox (per-worktree, disposable,
  # isolated from the host), so this is the intended escape hatch, not a
  # workaround of the safety check.
  export IS_SANDBOX=1
}

# A session resumes the agent's last conversation for the current directory
# when one is saved, and otherwise starts fresh (with the issue overview
# prompt). Deciding on the saved transcript, not on a "started before" marker,
# means a first session closed before anything was said still starts fresh,
# instead of failing on `--continue` with nothing to continue. The transcripts
# live on the box's home volume, so they go away with the box.
#   claude: $CLAUDE_CONFIG_DIR/projects/<cwd, non-alphanumerics as "-">/*.jsonl
#   pi:     $PI_CODING_AGENT_DIR/sessions/--<cwd without leading "/", "/" and ":" as "-">--/*.jsonl
has_saved_conversation() {
  local agent="$1" directory key

  case "$agent" in
    claude) directory="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/${PWD//[^A-Za-z0-9]/-}" ;;
    pi)
      key="${PWD#/}"
      directory="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/sessions/--${key//[\/:]/-}--"
      ;;
    *) return 2 ;;
  esac

  compgen -G "$directory/*.jsonl" >/dev/null
}

# pi's model defaults (defaultProvider, defaultModel, enabledModels) from the
# baked settings, merged into a box's settings.json where they are missing:
# the baked file is copied into the home volume only once, so boxes created
# before a default changed would never get it, and what the user set wins.
apply_pi_model_defaults() {
  local settings="$1" baked="$2" merged

  merged="$(jq --slurpfile baked "$baked" \
    '($baked[0] | {defaultProvider, defaultModel, enabledModels} | with_entries(select(.value != null))) + .' \
    "$settings")"
  printf '%s\n' "$merged" > "$settings"
}

exec_claude() {
  local ticket="${1:-}"

  # Render on the main screen so the host terminal keeps native scrollback and
  # text selection across the attach. On the alternate screen, mouse capture
  # blocks selection, and without it the terminal turns the scroll wheel into
  # Up/Down keys, which page through prompt history.
  export CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1

  # wt-attach forwards the host's TERM, but the image carries only the
  # common terminfo entries; for one it lacks (xterm-ghostty, xterm-kitty),
  # ncurses tools in the session fail with "unknown terminal type".
  if [[ -n "${TERM:-}" ]] && ! infocmp "$TERM" >/dev/null 2>&1; then
    export TERM=xterm-256color
  fi

  if has_saved_conversation claude; then
    exec claude --dangerously-skip-permissions --continue
  fi

  if [[ "$ticket" =~ ^GH-([0-9]+)$ ]]; then
    exec claude --dangerously-skip-permissions \
      "Make an overview of GitHub issue #${BASH_REMATCH[1]} (use \`gh issue view ${BASH_REMATCH[1]} --comments\`)."
  fi

  exec claude --dangerously-skip-permissions
}

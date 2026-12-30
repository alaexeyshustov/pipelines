# Sandbox architecture

Coding agents (Claude Code, Pi) work on GitHub issues without permission prompts, each in its own Podman container on macOS. The design keeps three things away from them: the host, real credentials, and the open network. Decisions and their reasons are in [adr/](adr/); day-to-day operation of the gateway is in [sandbox-network.md](sandbox-network.md).

```mermaid
flowchart LR
  subgraph host[macOS host]
    op[1Password<br/>Environment 'pipelines']
    helpers[.sandbox/bin<br/>wt-* · db_helper · sandbox-network]
    registry[(sandbox.sqlite)]
    clone[.sandbox/worktrees/&lt;clone&gt;]
  end
  subgraph vm[rootful podman machine · nftables]
    subgraph net[pipelines-sandbox-net]
      box1[pipelines-dev-gh-42<br/>rails :3000 · agent sessions]
      box2[pipelines-dev-scratch-…]
      gw[pipelines-sandbox-gateway<br/>nono proxy :3128 · Ollama relay :11434]
    end
  end
  helpers --> registry
  helpers -- podman --> box1
  op -- load-credentials --> helpers -- push --> gw
  clone -. bind mount .- box1
  box1 -- HTTPS_PROXY + phantom tokens --> gw
  gw -- real tokens, allowed hosts only --> internet((GitHub · Anthropic · OpenAI · …))
  box1 -- 127.0.0.1:&lt;port&gt; --> host
```

## Pieces

| Piece | Where | Role |
|---|---|---|
| Host helpers | `.sandbox/bin/` | `wt-*` commands (bash), `db_helper` (registry, cleanup; host Ruby), `sandbox-network` (gateway, firewall, `run-agent`). They run only from the primary checkout and never run git inside a clone, whose hooks and config the agent controls. |
| Registry | `.sandbox/bin/sandbox.sqlite` (gitignored) | `issues`, `worktrees` (identifier → clone path, ticket), `sandbox_containers` (identifier, profile, status, host port 3001–3099). |
| Clones | `.sandbox/worktrees/<name>` | Standalone, dissociated `git clone`s, one per issue (`GH-42`) or scratch task (`scratch-…`). Branches reach the primary only through GitHub. |
| Dev image | `.sandbox/profiles/dev/` → `localhost/pipelines-dev-agent-amd64:<tag>` | Claude Code, Pi, gh, chromium, rtk, zsh/oh-my-zsh, guard hooks; gems and the pnpm store baked from `origin/main`'s lockfiles. Tag = hash of the image definition. Built by `sandbox-image`. |
| Gateway | `.sandbox/gateway/` → `pipelines-sandbox-gateway` | The only way out of a box: nono TLS proxy with a host-allow policy, injects real credentials. |
| Network | `pipelines-sandbox-net` + VM nftables `inet pipelines_sandbox` | Boxes have no DNS and no route out except the gateway. |

## Containers

One long-lived container per worktree, `pipelines-dev-<clone>`, created by `sandbox-network run-agent`, which owns the hardening flags: `--cap-drop ALL` plus four file capabilities, `no-new-privileges`, `--pids-limit 2048`, 4g memory, `linux/amd64` (Rosetta). It refuses caller overrides of those flags and of any credential env var.

- **Mounts:** the clone at its exact host path (bind); per-box volumes `<box>-bundle-amd64` (`/bundle`), `<box>-node-modules-amd64` (in the clone) and `<box>-home` (`/root`: agent config and conversation history). The primary checkout, its databases and its secrets are never mounted.
- **PID 1 is `sandbox-entrypoint`** (idle, `--init`): installs the gateway CA, checks the proxy settings, writes the booted marker, sleeps. Markers, locks and the server pidfile are on a per-boot tmpfs, `/run/pipelines-sandbox`. Everything else is `podman exec`:
  - `sandbox-setup` (one run under `flock`, fails fast): waits for boot, installs dependency drift, git hooks, GitHub over HTTPS, RBS collection, `db:prepare` + the shared login `dev@example.com` / `password`, one-shot JS/CSS builds, starts the server, writes the ready marker. Log: `<clone>/log/sandbox-setup.log`.
  - `sandbox-server`: singleton `rails server` on :3000 with a restart loop, published on `127.0.0.1:<port>`.
  - `claude-session` / `pi-session`: one agent session; resumes that agent's last conversation for the clone if one is saved.
  - `sandbox-shell`: login zsh, used by Zed's terminal.
- **Database:** each box creates and seeds its own development database; nothing is copied from the primary.
- **Guards inside the box:** Claude's managed settings and `guard-bash` (baked into `/etc` and `/usr/local/lib`, outside the agent-writable home) deny secret reads and destructive git, and ask before `git push` or `gh` writes. They are pattern-based; the real controls are the missing secrets and the gateway.

## 1Password integration

1Password stays on the host. Boxes and the gateway never talk to it.

1. You sign in on the host: `eval "$(op signin)"`.
2. `wt-init` / `wt-attach` (or `sandbox-network load-credentials` alone) read `GH_TOKEN`, `OPENAI_API_KEY` and `MISTRAL_API_KEY` from the 1Password Environment `SANDBOX_OP_ENVIRONMENT` (default `pipelines`), then drop the op session from their environment. `wt-init` hands over to `wt-attach` without a second read.
3. The values are piped over `podman exec -i` into `gateway-cred-store`, which writes them to the gateway's `/run/creds` tmpfs (root, mode 700). Never argv, never disk.
4. Boxes get only fixed **phantom** values for those three names. Every other secret in the Environment (`RAILS_MASTER_KEY`, `GMAIL_API_*`, …) stays on the host.

A gateway restart empties `/run/creds`; requests then fail with 503 `managed_credential_unavailable` until the next `load-credentials`. A rotation in 1Password takes effect on the next push. `GH_TOKEN` must be a fine-grained PAT scoped to this repository. Details: [ADR 0004](adr/0004-credential-injection-at-the-gateway.md).

## nono (the egress gateway)

[nono](https://github.com/nolabs-ai/nono) is a pinned (version + SHA-256) TLS-intercepting proxy running in `pipelines-sandbox-gateway`:

- **Interception:** boxes trust a dedicated local CA (`~/.config/pipelines-sandbox/ca/`, never in the Keychain) and send all HTTP(S) through `HTTPS_PROXY=http://…@sandbox-gateway:3128`, authenticated with a proxy token. Because nono sees inside TLS, `.sandbox/gateway/policy.json` can allow by host, method and path (e.g. only this repository's GitHub paths). A bare host is tunnelled without inspection (`registry.npmjs.org`). Everything else is denied (`podman logs pipelines-sandbox-gateway | grep 'proxy request denied'`).
- **Credential injection:** for requests matching a credential route (`github_api`, `github_git`, `openai`, `mistral`), nono replaces the `Authorization` header with the real value, read on demand through `gateway-cred-read` from `/run/creds`. The phantom the agent sent is discarded; a leaked phantom is worthless.
- **Ollama:** a `socat` relay on `:11434` forwards to the host's Ollama.
- **Hardening:** read-only root, tmpfs for `/tmp` and `/run/creds`, all capabilities dropped, `ip_forward=0`. The VM's nftables drop new traffic from the bridge, so the gateway listeners are the only reachable services.
- **Reconciliation:** every `wt-init` / `wt-attach` runs `sandbox-network ensure`: it creates the network if missing (and refuses one with the wrong settings), reloads the firewall rules, and replaces the gateway when its fingerprint changed. A policy edit replaces only the gateway; boxes keep running.

Details: [ADR 0002](adr/0002-egress-gateway-nono-vm-firewall.md), [sandbox-network.md](sandbox-network.md).

## `wt-` commands

All take a worktree as `42`, `#42`, `GH-42`, an issue URL or a `scratch-…` name. Without one, `wt-init` makes a new scratch worktree, and `wt-attach` and `wt-recreate` use the clone you are in, or the latest one. Run them from the primary checkout.

| Command | What it does |
|---|---|
| `wt-init [<id>] [--claude\|--pi\|--zed] [--no-attach]` | Creates the clone (new branch from `origin/main`; an existing clone keeps its branch), builds the image if missing, loads credentials, creates or starts the box, runs setup, prints `http://127.0.0.1:<port>`, then `wt-attach` with the same flags. A box that is already running and ready is only attached. |
| `wt-attach [<id>] [--claude\|--pi\|--zed]` | Loads credentials and runs a session in the running box with `podman exec`: Claude (default), Pi, or Zed on the host with its terminal in the box. Never creates, starts or removes a container; warns when the box isn't ready or its launch config is stale. |
| `wt-recreate [<id>] [--keep-image] [--no-attach] [--dry-run]` | Removes the box and its volumes (agent history included), rebuilds the image without cache, then `wt-init`. The clone and its uncommitted work survive. |
| `wt-remove <id> [--force] [--keep-sessions]` | `<id>` is an issue, scratch name, clone folder or box name. Removes one worktree: its boxes (dev and any legacy profile), their volumes, the clone and its registry rows. Images stay. Refuses unpushed commits unless `--force`. Agent session history goes with the home volume; `--keep-sessions` first copies every Claude Code and Pi transcript (regular files only) to `~/.local/share/pipelines-sandbox/sessions/<id>/<time>/<box>/`, and refuses when a box is gone but its home volume remains. |
| `wt-cleanup [--dry-run] [--yes]` | Finds stale worktrees (issue closed or PR merged, marked finished, clone gone, scratch box stopped or missing) and orphaned boxes and volumes, lists them with any unpushed commits, asks `[y/N]`, removes them, then removes agent images no container uses. Folders it can't identify as sandbox clones are listed as kept. Never touches the gateway. |

`sandbox-image tag|build [--no-cache]` prints or builds the dev image; `sandbox-network load-credentials` re-pushes credentials on its own.

### Rules worth knowing

- Never `podman start` a box by hand: run `wt-init`, which reloads credentials and firewall rules first.
- A running box is never replaced; a stale one is replaced only while stopped, or by `wt-recreate`.
- Legacy `pipelines-claude-matt-*` / `pipelines-pi-*` boxes are not migrated; `wt-cleanup` removes them once stale.

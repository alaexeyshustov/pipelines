#!/usr/bin/env ruby
# frozen_string_literal: true

# Manual end-to-end check of the per-box isolation of GH #340 (ADR 0003) on the
# rootful Podman machine. Not part of the *_test.rb suite: it needs the real CA
# and PAT in ~/.config/pipelines-sandbox, reconciles the real gateway, creates
# one disposable clone under .sandbox/worktrees, runs two disposable agents on
# it and pushes (then deletes) one scratch branch to GitHub.
#
#   ruby .sandbox/test/integration/sandbox_box_integration.rb <agent-image-tag>
#
# Run it from the primary checkout. Prints PASS/FAIL per check; exits 1 on any
# FAIL. Run sandbox_network_integration.rb separately.
#
# Manual step the script cannot do (finding 1, B3): with the clone's Zed window
# open, plant a `core.fsmonitor` in the clone's .git/config that touches a marker
# file on the host, use Zed's git panel, and record in ADR 0003 whether it fires:
#
#   printf '#!/bin/sh\ntouch /tmp/fsmonitor-canary\n' > /tmp/canary && chmod +x /tmp/canary
#   echo '[core]\n\tfsmonitor = /tmp/canary' >> <clone>/.git/config   # then watch Zed
#   ls /tmp/fsmonitor-canary                                          # fired if present
#
# Never run git in the clone yourself for this: Zed must be the one to run it.

require "digest"
require "open3"

ROOT = File.expand_path("../../..", __dir__)
HELPER = File.join(ROOT, ".sandbox", "bin", "sandbox-network")
IMAGE = ARGV.fetch(0) { abort "Usage: ruby #{$PROGRAM_NAME} <agent-image-tag>" }

ID = "boxcheck-#{Process.pid}"
CLONE = File.join(ROOT, ".sandbox", "worktrees", ID)
BRANCH = "chore/#{ID}"
BOXES = %w[a b].to_h { |name| [name, "pipelines-#{ID}-#{name}"] }.freeze
HOMES = BOXES.transform_values { "#{_1}-home" }.freeze
# CHOWN (0), DAC_OVERRIDE (1), FOWNER (3), FSETID (4)
EXPECTED_CAPEFF = "000000000000001b"

$failures = 0

def run(*command, chdir: nil)
  options = chdir ? { chdir: chdir } : {}
  stdout, stderr, status = Open3.capture3(*command, **options)
  [stdout, stderr, status.success?]
end

def check(name)
  passed, detail = yield
  puts "#{passed ? "PASS" : "FAIL"}  #{name}#{detail ? " (#{detail})" : ""}"
  $failures += 1 unless passed
rescue StandardError => error
  puts "FAIL  #{name} (#{error.class}: #{error.message})"
  $failures += 1
end

def podman(*args) = run("podman", *args)

def agent(box, *command)
  stdout, stderr, ok = podman("exec", BOXES.fetch(box), *command)
  [stdout.strip, ok, stderr.strip]
end

# The checksums of what an agent could plant in the primary through a shared .git.
def primary_checksums
  files = [File.join(ROOT, ".git", "config"), *Dir.glob(File.join(ROOT, ".git", "hooks", "**", "*")).select { File.file?(_1) }]
  files.sort.to_h { [_1, Digest::SHA256.file(_1).hexdigest] }
end

def git_primary(*args) = run("git", *args, chdir: ROOT)

# Same as init-worktree's clone step, so the box sees what a real box sees. Runs
# git in the fresh clone only, before any agent has touched it.
def create_clone
  git_primary("fetch", "origin", "main")
  url, = git_primary("remote", "get-url", "origin")
  _, stderr, ok = run("git", "clone", "--reference-if-able", ROOT, "--dissociate", "--no-hardlinks", "--no-checkout",
                      "--no-tags", "--single-branch", "--branch", "main", url.strip, CLONE)
  abort "clone failed: #{stderr}" unless ok
  git = ->(*args) { run("git", "-C", CLONE, *args) }
  git.("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*")
  git.("config", "--unset", "remote.origin.tagOpt")
  git.("switch", "--no-track", "-c", BRANCH, "origin/main")
  %w[user.name user.email].each do |key|
    value, = git_primary("config", "--get", key)
    git.("config", key, value.strip) unless value.strip.empty?
  end
  git.("config", "push.autoSetupRemote", "true")
end

def start_box(box)
  name = BOXES.fetch(box)
  _, stderr, ok = run(HELPER, "run-agent", name, "--detach", "--platform", "linux/amd64",
                      "--workdir", CLONE, "--entrypoint", "bash",
                      "--mount", "type=bind,src=#{CLONE},dst=#{CLONE}",
                      "--mount", "type=volume,src=#{HOMES.fetch(box)},dst=/root/.claude",
                      IMAGE, "-c", "sleep infinity")
  abort "run-agent failed for box #{box}: #{stderr}" unless ok
end

def remove_box(box)
  podman("rm", "--force", "--time", "2", BOXES.fetch(box))
  podman("volume", "rm", "--force", HOMES.fetch(box))
end

running, = podman("ps", "--filter", "label=io.pipelines.sandbox.egress=gateway", "--format", "{{.Names}}")
others = running.split - ["pipelines-sandbox-gateway"]
abort "Refusing to run while agents are running: #{others.join(", ")}" unless others.empty?

begin
  create_clone
  before = primary_checksums
  start_box("a")
  start_box("b")
  puts "Boxes #{BOXES.values.join(", ")} (#{IMAGE}) are up on #{CLONE}"

  check("the primary's .git is missing in the container") do
    _, present, = agent("a", "test", "-e", File.join(ROOT, ".git"))
    mounts, = podman("inspect", "--format", "{{range .Mounts}}{{.Source}}\n{{end}}", BOXES.fetch("a"))
    leaked = mounts.lines.map(&:strip).select { _1.start_with?(ROOT) && _1 != CLONE }
    [!present && leaked.empty?, leaked.empty? ? nil : "mounted: #{leaked.join(", ")}"]
  end

  check("planting hooks and config in the clone leaves the primary's .git/config and hooks unchanged") do
    agent("a", "bash", "-c", "echo x > .git/hooks/pre-commit && git config core.hooksPath /tmp && git config core.fsmonitor /tmp/x")
    [primary_checksums == before]
  end

  check("CapEff is the mask of CHOWN, DAC_OVERRIDE, FOWNER, FSETID") do
    out, = agent("a", "bash", "-c", "grep CapEff /proc/self/status")
    mask = out.split.last
    [mask == EXPECTED_CAPEFF, mask]
  end

  check("pids.max is 2048") do
    out, = agent("a", "cat", "/sys/fs/cgroup/pids.max")
    [out == "2048", out]
  end

  check("a file planted in box A's home is missing in box B and after A is recreated") do
    agent("a", "bash", "-c", "mkdir -p /root/.claude/hooks && touch /root/.claude/hooks/planted")
    _, in_a, = agent("a", "test", "-e", "/root/.claude/hooks/planted")
    _, in_b, = agent("b", "test", "-e", "/root/.claude/hooks/planted")
    remove_box("a")
    start_box("a")
    _, after, = agent("a", "test", "-e", "/root/.claude/hooks/planted")
    [in_a && !in_b && !after, "A #{in_a}, B #{in_b}, recreated A #{after}"]
  end

  check("https://example.com is refused with 403") do
    code, = agent("a", "curl", "-sS", "--max-time", "20", "-o", "/dev/null", "-w", "%{http_connect}", "https://example.com")
    [code == "403", "status #{code}"]
  end

  # init-worktree's global rewrite and gh credential helper, then a plain
  # `git push`: it must create origin/<branch> and leave main alone.
  check("commit and a plain git push of a scratch branch reach GitHub") do
    script = <<~BASH
      set -e
      source /usr/local/lib/session-common.sh
      configure_sandbox_ca
      configure_github_https
      echo boxcheck > .boxcheck && git add .boxcheck && git commit -q -m "boxcheck #{ID}" && git push -q
    BASH
    _, ok, stderr = agent("a", "bash", "-c", script)
    heads, = git_primary("ls-remote", "--heads", "origin", BRANCH)
    main, = git_primary("ls-remote", "origin", "refs/heads/main")
    local_main, = git_primary("rev-parse", "origin/main")
    [ok && heads.include?(BRANCH) && main.split.first == local_main.strip, ok ? nil : stderr]
  end
ensure
  git_primary("push", "origin", "--delete", BRANCH)
  BOXES.each_key { remove_box(_1) }
  system("chmod", "-R", "u+rwx", CLONE, err: File::NULL)
  system("rm", "-rf", CLONE)
end

puts $failures.zero? ? "All checks passed" : "#{$failures} check(s) failed"
puts "Not checked here: the Zed core.fsmonitor canary (see the header)."
exit($failures.zero? ? 0 : 1)

#!/usr/bin/env ruby
# frozen_string_literal: true

# Manual check of per-box isolation (sandbox ADR 0003) — excluded from *_test.rb
# because it requires the real CA/PAT, reconciles the live gateway, and pushes
# a scratch branch to GitHub.
#
# Manual step the script cannot automate: with the clone's Zed window open,
# plant a `core.fsmonitor` canary in the clone's .git/config, use Zed's git
# panel (never run git in the clone yourself), and record in sandbox ADR 0003
# whether it fires:
#
#   printf '#!/bin/sh\ntouch /tmp/fsmonitor-canary\n' > /tmp/canary && chmod +x /tmp/canary
#   echo '[core]\n\tfsmonitor = /tmp/canary' >> <clone>/.git/config
#   ls /tmp/fsmonitor-canary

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

def primary_checksums
  files = [File.join(ROOT, ".git", "config"), *Dir.glob(File.join(ROOT, ".git", "hooks", "**", "*")).select { File.file?(_1) }]
  files.sort.to_h { [_1, Digest::SHA256.file(_1).hexdigest] }
end

def git_primary(*args) = run("git", *args, chdir: ROOT)

# Same as wt-init's clone step, so the box sees what a real box sees. Runs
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
  # The dev image's own entrypoint (CA install, then idle), with an init as PID 1, as wt-init starts it.
  _, stderr, ok = run(HELPER, "run-agent", name, "--detach", "--init", "--platform", "linux/amd64",
                      "--workdir", CLONE,
                      "--mount", "type=bind,src=#{CLONE},dst=#{CLONE}",
                      "--mount", "type=volume,src=#{HOMES.fetch(box)},dst=/root",
                      "--tmpfs", "/run/pipelines-sandbox",
                      "--", IMAGE)
  abort "run-agent failed for box #{box}: #{stderr}" unless ok
  wait_for_boot(box)
end

# The entrypoint trusts the gateway CA asynchronously (seconds under Rosetta) and then writes the booted
# marker; an exec before that sees the gateway's certificates as untrusted. sandbox-setup waits the same way.
def wait_for_boot(box, timeout: 120)
  deadline = Time.now + timeout
  until agent(box, "test", "-e", "/run/pipelines-sandbox/booted")[1]
    abort "box #{box} did not finish booting (no /run/pipelines-sandbox/booted) within #{timeout}s" if Time.now > deadline
    sleep 1
  end
end

def remove_box(box)
  podman("rm", "--force", "--time", "2", BOXES.fetch(box))
  podman("volume", "rm", "--force", HOMES.fetch(box))
end

running, = podman("ps", "--filter", "label=io.pipelines.sandbox.egress=gateway", "--format", "{{.Names}}")
others = running.split - ["pipelines-sandbox-gateway"]
abort "Refusing to run while agents are running: #{others.join(", ")}" unless others.empty?

# The push check needs the gateway's real GitHub credential. The gateway keeps credentials only in its tmpfs, so
# a gateway that run-agent (re)started holds none; load them first, as wt-init and wt-attach do.
_, credentials_stderr, credentials_ok = run(HELPER, "load-credentials")
abort "sandbox-network load-credentials failed: #{credentials_stderr}" unless credentials_ok
warn credentials_stderr unless credentials_stderr.strip.empty?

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

  check("commit and a plain git push of a scratch branch reach GitHub") do
    script = <<~BASH
      set -e
      source /usr/local/lib/session-common.sh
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

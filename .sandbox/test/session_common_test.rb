require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

class SessionCommonTest < Minitest::Test
  SESSION_COMMON = File.expand_path("../profiles/lib/session-common.sh", __dir__)

  def setup
    @workspace = Dir.mktmpdir("session-common-test")
  end

  def teardown
    FileUtils.remove_entry(@workspace)
  end

  def test_dependency_fingerprint_tolerates_missing_files
    File.write(File.join(@workspace, "Gemfile"), "source 'https://rubygems.org'\n")

    stdout, stderr, status = run_bash(<<~'SH')
      fingerprint="$(dependency_fingerprint Gemfile Gemfile.lock .bundle/config)"
      printf 'fingerprint=%s\n' "$fingerprint"
    SH

    assert status.success?, "session aborted under set -e: #{stderr}"
    assert_match(/\Afingerprint=\h{64}\n\z/, stdout)
  end

  def test_dependency_fingerprint_changes_with_file_contents
    gemfile = File.join(@workspace, "Gemfile")
    script = %q(dependency_fingerprint Gemfile .bundle/config)

    File.write(gemfile, "a\n")
    first, = run_bash(script)
    File.write(gemfile, "b\n")
    second, = run_bash(script)

    refute_equal first, second
  end

  def test_exec_claude_leaves_scrolling_and_selection_to_the_host_terminal
    write_stub("claude", "printf 'alt_screen_off=%s disable_mouse=%s\\n' \"${CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN:-}\" \"${CLAUDE_CODE_DISABLE_MOUSE:-}\"\n")

    stdout, stderr, status = run_bash(%(PATH="#{@workspace}:$PATH" exec_claude))

    assert status.success?, stderr
    assert_equal "alt_screen_off=1 disable_mouse=\n", stdout
  end

  # attach-worktree forwards the host's TERM; the image only knows the common
  # entries, and an unknown one (xterm-ghostty, xterm-kitty) breaks ncurses tools.
  def test_exec_claude_falls_back_to_xterm_256color_for_a_terminal_the_box_does_not_know
    write_stub("infocmp", "exit 1\n")
    write_stub("claude", "printf 'term=%s\\n' \"$TERM\"\n")

    stdout, stderr, status = run_bash(%(export TERM=xterm-ghostty PATH="#{@workspace}:$PATH"; exec_claude))

    assert status.success?, stderr
    assert_equal "term=xterm-256color\n", stdout
  end

  def test_exec_claude_keeps_a_terminal_the_box_knows
    write_stub("infocmp", "[[ \"$1\" == tmux-256color ]]\n")
    write_stub("claude", "printf 'term=%s\\n' \"$TERM\"\n")

    stdout, stderr, status = run_bash(%(export TERM=tmux-256color PATH="#{@workspace}:$PATH"; exec_claude))

    assert status.success?, stderr
    assert_equal "term=tmux-256color\n", stdout
  end

  def test_configure_github_https_routes_ssh_remotes_through_gh
    write_stub("gh", "printf '%s\\n' \"$*\" >> \"$HOME/gh-calls\"\n")

    _, stderr, status = run_bash(<<~SH)
      export HOME="#{@workspace}" GH_TOKEN=token PATH="#{@workspace}:$PATH"
      configure_github_https
      configure_github_https
    SH

    assert status.success?, stderr
    assert_equal "auth setup-git --hostname github.com\n" * 2, File.read(File.join(@workspace, "gh-calls"))
    assert_equal "https://github.com/owner/repo.git\n", remote_url("git@github.com:owner/repo.git")
  end

  def test_configure_github_https_skips_without_a_token
    _, stderr, status = run_bash(%(export HOME="#{@workspace}"; unset GH_TOKEN; configure_github_https))

    assert status.success?, stderr
    refute File.exist?(File.join(@workspace, ".gitconfig"))
  end

  # Each box has its own home volume; Claude Code needs .claude.json to skip
  # onboarding. Existing state (the box's own history) is never overwritten.
  def test_seed_claude_home_writes_the_onboarding_seed_only_when_missing
    home = File.join(@workspace, "claude-home")
    seed = File.join(home, ".claude.json")

    _, stderr, status = run_bash(%(export CLAUDE_CONFIG_DIR="#{home}"; seed_claude_home))
    assert status.success?, stderr
    assert_equal true, JSON.parse(File.read(seed)).fetch("hasCompletedOnboarding")

    File.write(seed, %({"hasCompletedOnboarding":true,"projects":{"/x":{}}}))
    _, stderr, status = run_bash(%(export CLAUDE_CONFIG_DIR="#{home}"; seed_claude_home))
    assert status.success?, stderr
    assert_equal %({"hasCompletedOnboarding":true,"projects":{"/x":{}}}), File.read(seed)
  end

  def test_both_claude_sessions_seed_the_claude_home
    Dir[File.expand_path("../profiles/claude-*/claude-session", __dir__)].each do |script|
      assert_match(/^seed_claude_home$/, File.read(script), script)
    end
  end

  def test_pnpm_store_lives_inside_the_node_modules_volume
    assert_equal "#{File.realpath(@workspace)}/node_modules/.pnpm-store", run_bash("pnpm_store_dir").first
  end

  # Every pnpm call, including the recovery paths, uses the per-box store.
  def test_pnpm_installs_use_the_store_inside_node_modules_only
    FileUtils.mkdir_p(File.join(@workspace, "node_modules"))
    File.write(File.join(@workspace, "package.json"), "{}\n")
    calls = File.join(@workspace, "pnpm-calls")
    write_stub("pnpm", <<~'SH')
      printf '%s\n' "$*" >> "$PNPM_CALLS"
      if [[ "$*" == *--frozen-lockfile* && ! -e "$PNPM_CALLS.failed" ]]; then
        touch "$PNPM_CALLS.failed"
        echo ERR_PNPM_TARBALL_INTEGRITY >&2
        exit 1
      fi
    SH

    _, stderr, status = run_bash(%(export PNPM_CALLS="#{calls}" PATH="#{@workspace}:$PATH"; install_pnpm_dependencies))

    assert status.success?, stderr
    lines = File.readlines(calls, chomp: true)
    assert_equal 4, lines.size, "install, prune, lockfile refresh, frozen install"
    lines.each do |line|
      assert_includes line, "--store-dir #{File.realpath(@workspace)}/node_modules/.pnpm-store"
      refute_includes line, "/pnpm/store"
    end
  end

  # pnpm 11 may read only pnpm_config_*; an agent-run `pnpm add` must use the
  # per-box store too, so both spellings are exported for every pnpm call.
  def test_install_workspace_dependencies_exports_the_store_dir_for_pnpm
    store = "#{File.realpath(@workspace)}/node_modules/.pnpm-store"
    FileUtils.mkdir_p(File.join(@workspace, "node_modules"))
    File.write(File.join(@workspace, "package.json"), "{}\n")
    write_stub("pnpm", %(printf '%s|%s\\n' "${npm_config_store_dir:-}" "${pnpm_config_store_dir:-}" >> "$PNPM_ENV_LOG"\n))

    stdout, stderr, status = run_bash(<<~SH)
      export SANDBOX_WORKSPACE="#{@workspace}" PNPM_ENV_LOG="#{@workspace}/pnpm-env" PATH="#{@workspace}:$PATH"
      install_bundle_dependencies() { :; }
      install_rbs_collection() { :; }
      install_workspace_dependencies
      printf '%s|%s\\n' "${npm_config_store_dir:-}" "${pnpm_config_store_dir:-}"
    SH

    assert status.success?, stderr
    assert_equal "#{store}|#{store}\n", stdout, "both store-dir variables must be exported"
    assert_equal [ "#{store}|#{store}" ], File.readlines(File.join(@workspace, "pnpm-env"), chomp: true), "pnpm did not see both variables"
  end

  def test_configure_git_hooks_runs_husky_and_rewires_relative_hooks_path
    FileUtils.mkdir_p(File.join(@workspace, ".husky/_"))
    FileUtils.mkdir_p(File.join(@workspace, "node_modules/.bin"))
    Open3.capture3("git", "init", "-q", chdir: @workspace)
    Open3.capture3("git", "config", "--local", "core.hooksPath", "/host/only/path/.husky/_", chdir: @workspace)
    husky_log = File.join(@workspace, "husky.log")
    husky_bin = File.join(@workspace, "node_modules/.bin/husky")
    File.write(husky_bin, "#!/usr/bin/env bash\necho ran >> #{husky_log}\n")
    File.chmod(0o755, husky_bin)

    _, stderr, status = run_bash("configure_git_hooks")

    assert status.success?, stderr
    assert_equal "ran\n", File.read(husky_log)
    hooks_path, = Open3.capture2("git", "config", "--local", "--get", "core.hooksPath", chdir: @workspace)
    assert_equal ".husky/_", hooks_path.strip
  end

  def test_install_workspace_dependencies_configures_hooks_even_with_cached_node_modules
    FileUtils.mkdir_p(File.join(@workspace, ".husky/_"))
    FileUtils.mkdir_p(File.join(@workspace, "node_modules"))
    File.write(File.join(@workspace, "package.json"), "{}\n")
    Open3.capture3("git", "init", "-q", chdir: @workspace)
    fingerprint, = run_bash("dependency_fingerprint package.json pnpm-lock.yaml .npmrc")
    File.write(File.join(@workspace, "node_modules/.pipelines-pnpm-lock.sha256"), fingerprint)

    _, stderr, status = run_bash(<<~SH)
      export SANDBOX_WORKSPACE="#{@workspace}"
      install_bundle_dependencies() { :; }
      install_rbs_collection() { :; }
      install_workspace_dependencies
    SH

    assert status.success?, stderr
    hooks_path, = Open3.capture2("git", "config", "--local", "--get", "core.hooksPath", chdir: @workspace)
    assert_equal ".husky/_", hooks_path.strip
  end

  def test_configure_sandbox_ca_refuses_without_the_certificate
    environment = ca_environment(cert: File.join(@workspace, "missing.crt"))
    _, stderr, status = run_bash("#{environment}\nconfigure_sandbox_ca")

    assert_equal 1, status.exitstatus
    assert_match(%r{/run/sandbox-ca\.crt|attach-worktree}, stderr)
    assert_empty Dir.children(ca_store)
  end

  def test_configure_sandbox_ca_refuses_without_the_proxy
    environment = ca_environment(proxy: nil)
    _, stderr, status = run_bash("#{environment}\nconfigure_sandbox_ca")

    assert_equal 1, status.exitstatus
    assert_includes stderr, "HTTPS_PROXY"
    assert_empty Dir.children(ca_store)
  end

  def test_configure_sandbox_ca_installs_the_certificate_and_exports_the_trust_environment
    write_stub("update-ca-certificates", %(printf 'called present=%s\\n' "$([[ -f "$SANDBOX_CA_STORE/pipelines-sandbox.crt" ]] && echo yes || echo no)" >> "#{@workspace}/update.log"\n))
    stdout, stderr, status = run_bash(<<~SH)
      #{ca_environment}
      PATH="#{@workspace}:$PATH"
      configure_sandbox_ca
      for variable in SSL_CERT_FILE CURL_CA_BUNDLE REQUESTS_CA_BUNDLE BUNDLE_SSL_CA_CERT GIT_SSL_CAINFO NODE_EXTRA_CA_CERTS NODE_USE_ENV_PROXY CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC; do
        printf '%s=%s\\n' "$variable" "${!variable}"
      done
    SH

    assert status.success?, stderr
    assert_equal File.read(ca_cert), File.read(File.join(ca_store, "pipelines-sandbox.crt"))
    assert_equal "called present=yes\n", File.read(File.join(@workspace, "update.log"))
    bundle = "/etc/ssl/certs/ca-certificates.crt"
    assert_equal <<~EXPECTED, stdout
      SSL_CERT_FILE=#{bundle}
      CURL_CA_BUNDLE=#{bundle}
      REQUESTS_CA_BUNDLE=#{bundle}
      BUNDLE_SSL_CA_CERT=#{bundle}
      GIT_SSL_CAINFO=#{bundle}
      NODE_EXTRA_CA_CERTS=#{ca_cert}
      NODE_USE_ENV_PROXY=1
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
    EXPECTED
  end

  def test_both_claude_sessions_configure_the_sandbox_ca_before_anything_else
    lib_functions = File.read(SESSION_COMMON).scan(/^(\w+)\(\)/).flatten
    refute_empty lib_functions

    Dir[File.expand_path("../profiles/claude-*/claude-session", __dir__)].each do |script|
      source = File.read(script)
      functions = lib_functions + source.scan(/^(\w+)\(\)/).flatten
      calls = source.lines.filter_map { |line| line[/\A(\w+)(?:\s|\z)/, 1] }.select { functions.include?(_1) }

      assert_equal "configure_sandbox_ca", calls.first, "#{File.basename(File.dirname(script))} must call configure_sandbox_ca first (calls: #{calls})"
    end
  end

  private

  def ca_cert = File.join(@workspace, "sandbox-ca.crt")
  def ca_store = File.join(@workspace, "ca-store").tap { FileUtils.mkdir_p(_1) }

  # Shell that points the bootstrap at temporary paths; proxy: nil leaves
  # HTTPS_PROXY unset.
  def ca_environment(cert: ca_cert, proxy: "http://nono:secret@sandbox-gateway:3128")
    File.write(ca_cert, "-----BEGIN CERTIFICATE-----\nstub\n-----END CERTIFICATE-----\n")
    lines = [ "export SANDBOX_CA_CERT=#{cert} SANDBOX_CA_STORE=#{ca_store}" ]
    lines << (proxy ? "export HTTPS_PROXY=#{proxy}" : "unset HTTPS_PROXY https_proxy")
    lines.join("\n")
  end

  def run_bash(script)
    Open3.capture3("bash", "-c", "source #{SESSION_COMMON}\n#{script}", chdir: @workspace)
  end

  def write_stub(name, body)
    stub = File.join(@workspace, name)
    File.write(stub, "#!/usr/bin/env bash\n#{body}")
    File.chmod(0o755, stub)
  end

  # The URL git resolves for remote with the workspace as HOME, so the
  # workspace's .gitconfig URL rewrites apply.
  def remote_url(remote)
    url, = Open3.capture2({ "HOME" => @workspace }, "git", "ls-remote", "--get-url", remote, chdir: @workspace)
    url
  end
end

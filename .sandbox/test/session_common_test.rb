require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

class SessionCommonTest < Minitest::Test
  SESSION_COMMON = File.expand_path("../profiles/lib/session-common.sh", __dir__)
  DEV = File.expand_path("../profiles/dev", __dir__)
  SESSION_SCRIPTS = %w[claude-session pi-session].freeze
  # Both agents resume their last conversation with the same flag. Keep it in one place if pi or Claude Code change it.
  CLAUDE_RESUME_FLAG = "--continue".freeze
  PI_RESUME_FLAG = "--continue".freeze
  STORE = "/opt/pnpm-store".freeze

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

    stdout, stderr, status = run_bash(%(#{isolated_home}; PATH="#{@workspace}:$PATH" exec_claude))

    assert status.success?, stderr
    assert_equal "alt_screen_off=1 disable_mouse=\n", stdout
  end

  # wt-attach forwards the host's TERM; the image only knows the common
  # entries, and an unknown one (xterm-ghostty, xterm-kitty) breaks ncurses tools.
  def test_exec_claude_falls_back_to_xterm_256color_for_a_terminal_the_box_does_not_know
    write_stub("infocmp", "exit 1\n")
    write_stub("claude", "printf 'term=%s\\n' \"$TERM\"\n")

    stdout, stderr, status = run_bash(%(#{isolated_home}; export TERM=xterm-ghostty PATH="#{@workspace}:$PATH"; exec_claude))

    assert status.success?, stderr
    assert_equal "term=xterm-256color\n", stdout
  end

  # A session resumes the agent's saved conversation for the current directory; with none saved it starts
  # fresh with the issue overview prompt instead of repeating it on every attach.
  def test_exec_claude_starts_fresh_with_the_overview_when_no_conversation_is_saved
    calls = run_claude_session("GH-42")

    assert_includes calls, "Make an overview of GitHub issue #42"
    refute_includes calls, CLAUDE_RESUME_FLAG
    assert_includes calls, "--dangerously-skip-permissions"
  end

  def test_exec_claude_resumes_the_saved_conversation_without_the_overview
    save_transcript(File.join(box_home, ".claude", "projects", @workspace.gsub(/[^A-Za-z0-9]/, "-")))

    calls = run_claude_session("GH-42")

    assert_includes calls, CLAUDE_RESUME_FLAG
    refute_includes calls, "Make an overview", "a resumed conversation is not given the first prompt again"
    assert_includes calls, "--dangerously-skip-permissions"
  end

  # A first session closed before anything was saved leaves nothing to continue: `--continue` would fail.
  def test_exec_claude_starts_fresh_again_when_an_earlier_session_saved_nothing
    run_claude_session

    refute_includes run_claude_session, CLAUDE_RESUME_FLAG
  end

  def test_exec_claude_ignores_conversations_saved_for_another_directory
    save_transcript(File.join(box_home, ".claude", "projects", "-elsewhere"))

    refute_includes run_claude_session, CLAUDE_RESUME_FLAG
  end

  def test_has_saved_conversation_finds_pi_sessions_by_its_directory_key
    pi_dir = File.join(box_home, ".pi", "agent")
    script = %(export PI_CODING_AGENT_DIR="#{pi_dir}"; cd "#{@workspace}"; has_saved_conversation pi)

    refute run_bash(script).last.success?, "no pi session saved yet"

    save_transcript(File.join(pi_dir, "sessions", "--#{@workspace.delete_prefix('/').tr('/:', '--')}--"))
    assert run_bash(script).last.success?, "a pi session saved for this directory"
  end

  def test_the_pi_session_resumes_a_saved_conversation_and_otherwise_starts_with_the_overview
    script = File.join(DEV, "pi-session")
    assert File.file?(script), "#{script} does not exist yet"
    source = File.read(script)

    assert_match(/has_saved_conversation pi/, source)
    assert_includes source, "exec pi --mcp-project-servers allow #{PI_RESUME_FLAG}"
    assert_includes source, "Make an overview of GitHub issue"
  end

  # Without a default, pi starts on the first provider it finds, and the phantom OPENAI_API_KEY makes that
  # OpenAI. The router (Claude, then Ollama) comes first and OpenAI last.
  def test_pi_prefers_the_router_and_puts_openai_last
    settings = JSON.parse(File.read(File.join(DEV, "settings.json")))

    assert_equal "router", settings["defaultProvider"]
    assert_equal "default", settings["defaultModel"]
    models = settings.fetch("enabledModels")
    assert_equal "router/*", models.first
    openai = models.each_index.select { models[_1].start_with?("openai") }
    assert_equal (models.size - openai.size...models.size).to_a, openai, "OpenAI only after every other provider: #{models}"
  end

  # The baked settings.json is only copied into a box's home once; boxes created earlier get the model defaults
  # merged in, and anything the user set in the box wins.
  def test_pi_model_defaults_are_added_to_an_existing_settings_file_without_overriding_the_user
    baked = File.join(@workspace, "baked.json")
    File.write(baked, JSON.generate("defaultProvider" => "router", "defaultModel" => "default", "enabledModels" => [ "router/*", "openai/*" ], "packages" => [ "baked" ]))
    box = File.join(@workspace, "box.json")
    File.write(box, JSON.generate("defaultModel" => "claude-sonnet-5", "packages" => [ "mine" ], "theme" => "dark"))

    _, stderr, status = run_bash(%(apply_pi_model_defaults "#{box}" "#{baked}"))

    assert status.success?, stderr
    assert_equal(
      { "defaultProvider" => "router", "defaultModel" => "claude-sonnet-5", "enabledModels" => [ "router/*", "openai/*" ], "packages" => [ "mine" ], "theme" => "dark" },
      JSON.parse(File.read(box))
    )
  end

  def test_the_pi_session_applies_the_model_defaults_every_time
    assert_match(%r{apply_pi_model_defaults "\$PI_CODING_AGENT_DIR/settings\.json" /opt/pi-agent/settings\.json}, File.read(File.join(DEV, "pi-session")))
  end

  def test_exec_claude_keeps_a_terminal_the_box_knows
    write_stub("infocmp", "[[ \"$1\" == tmux-256color ]]\n")
    write_stub("claude", "printf 'term=%s\\n' \"$TERM\"\n")

    stdout, stderr, status = run_bash(%(#{isolated_home}; export TERM=tmux-256color PATH="#{@workspace}:$PATH"; exec_claude))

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

  def test_both_sessions_seed_the_claude_home
    SESSION_SCRIPTS.each do |name|
      script = File.join(DEV, name)
      assert File.file?(script), "#{script} does not exist yet"
      assert_match(/^seed_claude_home$/, File.read(script), script)
    end
  end

  # Gems and node modules are baked into the image and topped up by sandbox-setup, once per box; a session only
  # starts the agent.
  def test_sessions_install_nothing_and_leave_the_ca_to_the_entrypoint
    SESSION_SCRIPTS.each do |name|
      script = File.join(DEV, name)
      assert File.file?(script), "#{script} does not exist yet"
      source = File.read(script)

      refute_includes source, "install_workspace_dependencies", name
      refute_includes source, "install_pnpm_dependencies", name
      refute_includes source, "install_bundle_dependencies", name
      refute_match(/^configure_sandbox_ca$/, source, "#{name}: the entrypoint trusts the CA once per box")
    end
  end

  def test_pnpm_store_is_the_one_baked_into_the_image
    assert_equal STORE, run_bash("pnpm_store_dir").first
  end

  # The image holds the pnpm store, so the install tries the store alone first and only then the network.
  def test_pnpm_installs_use_the_baked_store_offline_first
    pnpm_calls = stub_pnpm("exit 0\n")

    _, stderr, status = run_pnpm_install

    assert status.success?, stderr
    assert_equal 1, pnpm_calls.call.size, "an offline install that works is the only install"
    assert_includes pnpm_calls.call.first, "install --offline --frozen-lockfile"
    pnpm_calls.call.each do |line|
      refute_includes line, "node_modules/.pnpm-store"
      refute_includes line, "/pnpm/store"
    end
  end

  def test_pnpm_falls_back_to_the_network_when_the_offline_install_cannot_finish
    pnpm_calls = stub_pnpm(<<~'SH')
      if [[ "$*" == *--offline* ]]; then
        echo ERR_PNPM_NO_OFFLINE_TARBALL >&2
        exit 1
      fi
    SH

    _, stderr, status = run_pnpm_install

    assert status.success?, stderr
    lines = pnpm_calls.call
    assert_equal 2, lines.size
    assert_includes lines.first, "--offline"
    assert_includes lines.last, "--frozen-lockfile"
    refute_includes lines.last, "--offline"
  end

  def test_a_republished_package_still_gets_its_lockfile_refreshed_after_the_offline_attempt
    pnpm_calls = stub_pnpm(<<~'SH')
      if [[ "$*" == *--frozen-lockfile* && ! -e "$PNPM_CALLS.refreshed" ]]; then
        echo ERR_PNPM_TARBALL_INTEGRITY >&2
        exit 1
      fi
      [[ "$*" != *--update-checksums* ]] || touch "$PNPM_CALLS.refreshed"
    SH

    _, stderr, status = run_pnpm_install

    assert status.success?, stderr
    lines = pnpm_calls.call
    assert(lines.any? { _1.include?("store prune") }, lines.inspect)
    assert(lines.any? { _1.include?("--lockfile-only") && _1.include?("--update-checksums") }, lines.inspect)
    assert_includes lines.last, "--frozen-lockfile", "the final install is frozen again"
  end

  def test_an_outdated_lockfile_is_refreshed_to_match_package_json
    pnpm_calls = stub_pnpm(<<~'SH')
      if [[ "$*" == *--frozen-lockfile* && ! -e "$PNPM_CALLS.refreshed" ]]; then
        echo ERR_PNPM_OUTDATED_LOCKFILE >&2
        exit 1
      fi
      [[ "$*" != *--lockfile-only* ]] || touch "$PNPM_CALLS.refreshed"
    SH

    _, stderr, status = run_pnpm_install

    assert status.success?, stderr
    assert(pnpm_calls.call.any? { _1.include?("--lockfile-only") && !_1.include?("--update-checksums") }, pnpm_calls.call.inspect)
  end

  def test_an_unknown_pnpm_failure_stops_the_install
    stub_pnpm(%(echo ERR_SOMETHING_ELSE >&2\nexit 1\n))

    _, _, status = run_pnpm_install

    refute status.success?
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

  def test_configure_sandbox_ca_refuses_without_the_certificate
    environment = ca_environment(cert: File.join(@workspace, "missing.crt"))
    _, stderr, status = run_bash("#{environment}\nconfigure_sandbox_ca")

    assert_equal 1, status.exitstatus
    assert_match(%r{/run/sandbox-ca\.crt}, stderr)
    assert_includes stderr, "wt-init"
    refute_includes stderr, "attach-worktree"
    assert_empty Dir.children(ca_store)
  end

  def test_configure_sandbox_ca_refuses_without_the_proxy
    environment = ca_environment(proxy: nil)
    _, stderr, status = run_bash("#{environment}\nconfigure_sandbox_ca")

    assert_equal 1, status.exitstatus
    assert_includes stderr, "HTTPS_PROXY"
    assert_empty Dir.children(ca_store)
  end

  # The trust variables (SSL_CERT_FILE, NODE_EXTRA_CA_CERTS, ...) are ENV in the image; the entrypoint only installs
  # this box's CA certificate into the system store, once.
  def test_configure_sandbox_ca_installs_the_certificate_into_the_system_store
    write_stub("update-ca-certificates", %(printf 'called present=%s\\n' "$([[ -f "$SANDBOX_CA_STORE/pipelines-sandbox.crt" ]] && echo yes || echo no)" >> "#{@workspace}/update.log"\n))
    _, stderr, status = run_bash(<<~SH)
      #{ca_environment}
      PATH="#{@workspace}:$PATH"
      configure_sandbox_ca
    SH

    assert status.success?, stderr
    assert_equal File.read(ca_cert), File.read(File.join(ca_store, "pipelines-sandbox.crt"))
    assert_equal "called present=yes\n", File.read(File.join(@workspace, "update.log"))
  end

  def test_the_entrypoint_trusts_the_ca_and_checks_the_proxy
    entrypoint = File.join(DEV, "sandbox-entrypoint")
    assert File.file?(entrypoint), "#{entrypoint} does not exist yet"
    source = File.read(entrypoint)

    assert_match(/configure_sandbox_ca|update-ca-certificates/, source)
    assert_includes source, "HTTPS_PROXY" if source.include?("update-ca-certificates")
  end

  private

  # exec_claude records that a session started in the agent's home; keep that off the developer's own ~/.claude.
  def isolated_home = %(export HOME="#{@workspace}" CLAUDE_CONFIG_DIR="#{@workspace}/.claude")

  def box_home = File.join(@workspace, "box-home")

  def save_transcript(directory)
    FileUtils.mkdir_p(directory)
    File.write(File.join(directory, "session.jsonl"), "{}\n")
  end

  # Runs exec_claude from the workspace with a stub claude and returns the arguments it was given.
  def run_claude_session(ticket = nil)
    calls = File.join(@workspace, "claude-calls")
    File.delete(calls) if File.exist?(calls)
    write_stub("claude", %(printf '%s\\n' "$*" > "#{calls}"\n))
    environment = %(export HOME="#{box_home}" CLAUDE_CONFIG_DIR="#{box_home}/.claude" PATH="#{@workspace}:$PATH"; mkdir -p "$HOME"; cd "#{@workspace}")

    _, stderr, status = run_bash("#{environment}\nexec_claude #{ticket}")
    assert status.success?, stderr
    File.read(calls)
  end

  def ca_cert = File.join(@workspace, "sandbox-ca.crt")
  def ca_store = File.join(@workspace, "ca-store").tap { FileUtils.mkdir_p(_1) }

  def ca_environment(cert: ca_cert, proxy: "http://nono:secret@sandbox-gateway:3128")
    File.write(ca_cert, "-----BEGIN CERTIFICATE-----\nstub\n-----END CERTIFICATE-----\n")
    lines = [ "export SANDBOX_CA_CERT=#{cert} SANDBOX_CA_STORE=#{ca_store}" ]
    lines << (proxy ? "export HTTPS_PROXY=#{proxy}" : "unset HTTPS_PROXY https_proxy")
    lines.join("\n")
  end

  def run_bash(script)
    Open3.capture3("bash", "-c", "source #{SESSION_COMMON}\n#{script}", chdir: @workspace)
  end

  # Logs every pnpm call to a file; returns a lambda reading the logged lines.
  def stub_pnpm(body)
    calls = File.join(@workspace, "pnpm-calls")
    FileUtils.mkdir_p(File.join(@workspace, "node_modules"))
    File.write(File.join(@workspace, "package.json"), "{}\n")
    write_stub("pnpm", %(printf '%s\\n' "$*" >> "$PNPM_CALLS"\n#{body}))
    -> { File.exist?(calls) ? File.readlines(calls, chomp: true) : [] }
  end

  def run_pnpm_install
    run_bash(%(export PNPM_CALLS="#{File.join(@workspace, "pnpm-calls")}" PATH="#{@workspace}:$PATH"; install_pnpm_dependencies))
  end

  def write_stub(name, body)
    stub = File.join(@workspace, name)
    File.write(stub, "#!/usr/bin/env bash\n#{body}")
    File.chmod(0o755, stub)
  end

  # Uses @workspace as HOME so the workspace's .gitconfig URL rewrites apply.
  def remote_url(remote)
    url, = Open3.capture2({ "HOME" => @workspace }, "git", "ls-remote", "--get-url", remote, chdir: @workspace)
    url
  end
end

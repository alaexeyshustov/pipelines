require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "wt_fakes"

# wt-attach only starts the agent session (or Zed) in the running per-worktree
# container: it never builds, creates, starts, stops or removes anything.
class WtAttachTest < Minitest::Test
  SANDBOX = File.expand_path("..", __dir__)
  ROOT = File.expand_path("..", SANDBOX)
  IDENTIFIER = "GH-42".freeze
  CONTAINER = "pipelines-dev-gh-42-fix-thing".freeze
  PRIVILEGE_FLAGS = %w[--privileged --user -u --env-file --env-host].freeze
  LIFECYCLE = %w[run start stop rm restart kill create build].freeze

  def setup
    @root = File.realpath(Dir.mktmpdir("wt-attach-test"))
    @repo = File.join(@root, "repo")
    @home = File.join(@root, "home")
    @bin = File.join(@root, "bin")
    @podman_log = File.join(@root, "podman.log")
    @podman_state = File.join(@root, "podman-state.json")
    @network_log = File.join(@root, "network.log")
    @tool_log = File.join(@root, "tools.log")
    @clone = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")
    build_primary
    build_stubs
    register_clone
    seed_container
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_the_default_session_is_claude_started_by_exec_in_the_running_container
    _, stderr, status = attach

    assert status.success?, stderr
    argv = session_call.fetch("argv")
    assert_equal "exec", argv.first
    assert_equal [ CONTAINER, "claude-session", IDENTIFIER ], argv.last(3), "the ticket reaches the session script"
    assert_includes argv, "--interactive"
    assert_includes argv, "--tty"
    assert_equal @clone, argv[argv.index("--workdir") + 1]
  end

  def test_pi_selects_the_pi_session
    _, stderr, status = attach({ "HERDR_ENV" => "1" }, [ "--pi" ])

    assert status.success?, stderr
    session = session_call
    assert_equal [ CONTAINER, "pi-session", IDENTIFIER ], session.fetch("argv").last(3)
    assert_equal "pi", session.dig("env", "HERDR_AGENT")
  end

  def test_claude_can_be_named_explicitly
    _, stderr, status = attach({}, [ "--claude" ])

    assert status.success?, stderr
    assert_includes session_call.fetch("argv"), "claude-session"
  end

  def test_the_session_flag_may_precede_the_identifier
    _, stderr, status = Open3.capture3(environment, File.join(@repo, ".sandbox/bin/wt-attach"), "--pi", IDENTIFIER,
                                       chdir: @repo, stdin_data: "")

    assert status.success?, stderr
    assert_includes session_call.fetch("argv"), "pi-session"
  end

  def test_inside_herdr_the_claude_agent_is_named_on_the_podman_command
    _, stderr, status = attach("HERDR_ENV" => "1")

    assert status.success?, stderr
    assert_equal "claude", session_call.dig("env", "HERDR_AGENT")
  end

  def test_outside_herdr_the_agent_is_not_named
    _, stderr, status = attach

    assert status.success?, stderr
    assert_nil session_call.dig("env", "HERDR_AGENT")
  end

  # Herdr only reads the hint from the host process; inside the container it
  # would mean nothing, and no host variable reaches the box unasked.
  def test_herdr_variables_never_reach_the_container
    _, stderr, status = attach("HERDR_ENV" => "1", "HERDR_PANE_ID" => "w1:p1")

    assert status.success?, stderr
    assert_empty env_arguments(session_call.fetch("argv")).grep(/\AHERDR_/)
  end

  # Without them podman -t gives the box TERM=xterm and no COLORTERM, and the
  # agent's TUI falls back to 16 colours.
  def test_terminal_capabilities_reach_the_container
    _, stderr, status = attach("TERM" => "xterm-256color", "COLORTERM" => "truecolor")

    assert status.success?, stderr
    forwarded = env_arguments(session_call.fetch("argv"))
    assert_includes forwarded, "TERM=xterm-256color"
    assert_includes forwarded, "COLORTERM=truecolor"
  end

  def test_unset_or_dumb_terminal_capabilities_are_not_forwarded
    _, stderr, status = attach("TERM" => "dumb", "COLORTERM" => nil)

    assert status.success?, stderr
    assert_empty env_arguments(session_call.fetch("argv")).grep(/\A(?:TERM|COLORTERM)\b/)
  end

  # Resuming the agent's last conversation is the session script's job, not a
  # host flag.
  def test_the_host_command_does_not_decide_between_resume_and_fresh
    _, stderr, status = attach

    assert status.success?, stderr
    refute_includes session_call.fetch("argv"), "--continue"
  end

  def test_the_exec_never_asks_for_privileges_or_host_environment
    [ [], [ "--pi" ] ].each do |flags|
      FileUtils.rm_f(@podman_log)
      _, stderr, status = attach({}, flags)

      assert status.success?, stderr
      assert_empty session_call.fetch("argv") & PRIVILEGE_FLAGS, flags.inspect
    end
  end

  # R2/R3: one command does the 1Password read, ensure and the push, and nothing else calls ensure.
  def test_load_credentials_is_the_first_network_helper_call_and_the_only_credential_read
    _, stderr, status = attach

    assert status.success?, stderr
    assert_equal "load-credentials", network_calls.first
    refute_includes network_calls, "ensure", "load-credentials replaces ensure"
    assert_equal 1, network_calls.count("load-credentials")
  end

  # The handover marker from wt-init counts only for the process wt-init exec'd into; a value left in a shell
  # never skips the read.
  def test_a_handover_marker_from_another_process_still_loads_credentials
    _, stderr, status = attach("SANDBOX_CREDENTIALS_LOADED_PID" => "1")

    assert status.success?, stderr
    assert_equal 1, network_calls.count("load-credentials")
  end

  def test_a_failed_load_credentials_stops_before_any_podman_call
    _, stderr, status = attach("STUB_LOAD_STATUS" => "1")

    refute status.success?, stderr
    assert_equal [ "load-credentials" ], network_calls
    refute_path_exists @podman_log, "podman ran after a failed load-credentials"
  end

  def test_a_missing_container_says_to_run_wt_init_and_runs_nothing
    FileUtils.rm_f(@podman_state)

    _, stderr, status = attach

    refute status.success?
    assert_includes stderr, "wt-init"
    assert_includes stderr, IDENTIFIER
    assert_no_lifecycle_calls
    assert_empty session_calls
  end

  def test_a_stopped_container_is_not_started
    %w[exited created stopped configured].each do |state|
      FileUtils.rm_f(@podman_log)
      seed_container(status: state)

      _, stderr, status = attach

      refute status.success?, state
      assert_includes stderr, "wt-init", state
      assert_no_lifecycle_calls
      assert_empty session_calls, state
    end
  end

  def test_a_container_not_launched_through_the_gateway_is_refused
    seed_container(labels: {})

    _, stderr, status = attach

    refute status.success?
    assert_includes stderr, "wt-init"
    assert_no_lifecycle_calls
    assert_empty session_calls
  end

  def test_a_container_that_is_not_ready_warns_and_still_attaches
    seed_container(ready: false)

    _, stderr, status = attach

    assert status.success?, stderr
    assert_match(/not ready/i, stderr)
    assert_includes stderr, "wt-init"
    assert_equal 1, session_calls.size
  end

  def test_a_container_with_a_stale_launch_config_warns_to_recreate_and_is_never_replaced
    seed_container(labels: { WtFakes::EGRESS_LABEL => "gateway", WtFakes::LAUNCH_LABEL => "stale-config" })

    _, stderr, status = attach

    assert status.success?, stderr
    assert_includes stderr, "wt-recreate"
    assert_no_lifecycle_calls
    assert_equal 1, session_calls.size
  end

  def test_at_most_one_session_flag
    [ %w[--claude --pi], %w[--pi --zed], %w[--claude --zed] ].each do |flags|
      FileUtils.rm_f([ @podman_log, @network_log ])

      _, stderr, status = attach({}, flags)

      assert_equal 2, status.exitstatus, flags.inspect
      assert_match(/Usage/, stderr, flags.inspect)
      refute_path_exists @podman_log
    end
  end

  def test_profiles_and_codex_are_gone
    [ [ "--profile=pi" ], [ "--profile", "pi" ], [ "--codex" ], [ "pi" ], [ "--bogus" ] ].each do |flags|
      FileUtils.rm_f(@podman_log)

      _, stderr, status = attach({}, flags)

      refute status.success?, flags.inspect
      refute_includes stderr, "missing script"
      refute_empty stderr, flags.inspect
      assert_empty session_calls, flags.inspect
    end
  end

  # The usage text is the only place the credential flow is explained at the terminal: sign in first, what is read,
  # what is pushed, and that agents get nothing.
  def test_help_explains_the_host_side_credential_flow_and_runs_nothing
    stdout, stderr, status = attach({}, [ "--help" ])

    assert status.success?, stderr
    [
      %(eval "$(op signin)"), "attach never signs in", "sandbox-network load-credentials",
      "SANDBOX_OP_ENVIRONMENT (default: pipelines)", "GH_TOKEN, OPENAI_API_KEY, MISTRAL_API_KEY",
      "Agents get no 1Password", "within 30 seconds", "empties its credentials until the next push",
      "--claude", "--pi", "--zed"
    ].each { assert_includes stdout, _1 }
    refute_includes stdout, "--codex"
    refute_includes stdout, "--profile"
    refute_path_exists @network_log, "--help called sandbox-network"
    refute_path_exists @podman_log, "--help called podman"
  end

  def test_recreate_help_says_the_next_push_not_a_re_read_rotates_a_secret
    WtFakes.copy_script(File.join(SANDBOX, "bin", "wt-recreate"), File.join(@repo, ".sandbox/bin/wt-recreate"))
    stdout, stderr, status = Open3.capture3(
      { "PATH" => "#{@bin}:#{ENV.fetch("PATH")}", "FAKE_PODMAN_LOG" => @podman_log },
      File.join(@repo, ".sandbox/bin/wt-recreate"), "--help"
    )

    assert status.success?, stderr
    assert_includes stdout, "sandbox-network load-credentials"
    assert_includes stdout, "within 30 seconds"
    refute_match(/15 minutes|re-reads it/, stdout)
    refute_includes stdout, "--profile"
    refute_path_exists @podman_log, "--help called podman"
  end

  def test_zed_settings_are_ignored_by_git_through_the_tracked_gitignore
    assert_includes File.readlines(File.join(ROOT, ".gitignore"), chomp: true), "/.zed/"
  end

  def test_zed_writes_the_settings_from_inside_the_container_and_opens_the_clone
    _, stderr, status = attach({}, [ "--zed" ])

    assert status.success?, stderr
    lines = File.readlines(File.join(@clone, ".zed/settings.json"), chomp: true)
    assert_equal "// generated by wt-attach", lines.first
    settings = lines.join("\n")
    [ "#{@bin}/podman", "exec", "-it", "--workdir", @clone, "TERM=xterm-256color", "COLORTERM=truecolor", CONTAINER, "sandbox-shell" ].each do |part|
      assert_includes settings, part
    end
    assert_includes zed_calls, "-n #{@clone}"
    assert_empty session_calls, "--zed starts no agent"
    assert(podman_calls.any? { _1.fetch("argv").first == "exec" && _1.fetch("argv").include?(CONTAINER) },
           "the settings are written through podman exec")
  end

  def test_zed_overwrites_its_own_previous_settings_only
    FileUtils.mkdir_p(File.join(@clone, ".zed"))
    File.write(File.join(@clone, ".zed/settings.json"), "// generated by wt-attach\n{ \"old\": true }\n")

    _, stderr, status = attach({}, [ "--zed" ])

    assert status.success?, stderr
    refute_includes File.read(File.join(@clone, ".zed/settings.json")), "\"old\""
    assert_includes zed_calls, "-n #{@clone}"
  end

  def test_zed_refuses_settings_it_did_not_write_and_does_not_open_zed
    FileUtils.mkdir_p(File.join(@clone, ".zed"))
    File.write(File.join(@clone, ".zed/settings.json"), "{ \"theme\": \"mine\" }\n")

    _, stderr, status = attach({}, [ "--zed" ])

    refute status.success?
    assert_includes stderr, ".zed/settings.json"
    assert_equal "{ \"theme\": \"mine\" }\n", File.read(File.join(@clone, ".zed/settings.json"))
    assert_empty zed_calls
  end

  def test_zed_writes_no_git_exclude_and_nothing_into_the_primary
    exclude = File.join(@clone, ".git/info/exclude")
    before = File.exist?(exclude) ? File.read(exclude) : nil

    _, stderr, status = attach({}, [ "--zed" ])

    assert status.success?, stderr
    assert_equal before, (File.exist?(exclude) ? File.read(exclude) : nil), "the git exclude file changed"
    refute_path_exists File.join(@repo, ".zed")
  end

  def test_zed_needs_the_running_container
    FileUtils.rm_f(@podman_state)

    _, stderr, status = attach({}, [ "--zed" ])

    refute status.success?
    assert_includes stderr, "wt-init"
    assert_empty zed_calls
  end

  def test_zed_must_be_installed_for_zed_only
    FileUtils.rm_f(File.join(@bin, "zed"))
    path = { "PATH" => "#{@bin}:#{File.dirname(RbConfig.ruby)}:/usr/bin:/bin" }

    _, stderr, status = attach(path, [ "--zed" ])
    refute status.success?
    assert_includes stderr, "Required command not found: zed"

    _, stderr, status = attach(path)
    assert status.success?, stderr
  end

  private

  def network_calls
    File.exist?(@network_log) ? File.readlines(@network_log, chomp: true).map { _1.split.first } : []
  end

  def zed_calls
    return [] unless File.exist?(@tool_log)

    File.readlines(@tool_log, chomp: true).map { _1.split("\t", 3) }.select { |tool, _, _| tool == "zed" }.map(&:last)
  end

  def podman_calls = WtFakes.calls(@podman_log)

  def session_calls
    podman_calls.select { |call| call.fetch("argv").first == "exec" && (call.fetch("argv") & %w[claude-session pi-session]).any? }
  end

  def session_call
    session_calls.last || flunk("no agent session was started: #{podman_calls.map { _1.fetch("argv") }}")
  end

  def assert_no_lifecycle_calls
    lifecycle = podman_calls.map { _1.fetch("argv") }.reject { _1.first == "exec" }.select { |argv| (argv & LIFECYCLE).any? }
    assert_empty lifecycle, "wt-attach must never create, start, stop or remove a container"
  end

  def build_primary
    _, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "init", "-q", "-b", "main", @repo)
    assert status.success?
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/bin"))
    %w[wt-attach db_helper db_helper.rb].each do |file|
      WtFakes.copy_script(File.join(SANDBOX, "bin", file), File.join(@repo, ".sandbox/bin", file))
    end
    FileUtils.mkdir_p(File.join(@home, ".claude-container"))
    File.write(File.join(@home, ".claude-container/oauth-token"), "token\n")
  end

  def build_stubs
    WtFakes.install_podman(@bin)
    WtFakes.write_executable(File.join(@repo, ".sandbox/bin/sandbox-network"), WtFakes.sandbox_network_source)
    FileUtils.cp(File.join(__dir__, "support/zed"), File.join(@bin, "zed"))
  end

  # A running, ready box launched through the gateway, as wt-init leaves it.
  def seed_container(status: "running", ready: true, labels: { WtFakes::EGRESS_LABEL => "gateway", WtFakes::LAUNCH_LABEL => "current" })
    state = { "containers" => { CONTAINER => { "status" => status, "labels" => labels, "ready" => ready } } }
    File.write(@podman_state, JSON.generate(state))
  end

  def register_clone
    FileUtils.mkdir_p(@clone)
    _, init_status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "init", "-q", "-b", "main", @clone)
    assert init_status.success?
    _, stderr, status = Open3.capture3(db_environment, File.join(@repo, ".sandbox/bin/db_helper"),
                                       "register_worktree", IDENTIFIER, @clone, "--ticket=#{IDENTIFIER}")
    assert status.success?, stderr
  end

  def db_environment
    { "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"), "DB_HELPER_REPO_ROOT" => @repo }
  end

  def environment(extra = {})
    db_environment.merge(
      "HOME" => @home,
      "PATH" => "#{@bin}:#{ENV.fetch("PATH")}",
      "FAKE_PODMAN_LOG" => @podman_log,
      "FAKE_PODMAN_STATE" => @podman_state,
      "FAKE_NETWORK_LOG" => @network_log,
      "STUB_TOOL_LOG" => @tool_log,
      "TERM" => nil, "COLORTERM" => nil,
      "HERDR_ENV" => nil, "HERDR_AGENT" => nil, "HERDR_PANE_ID" => nil, "HERDR_SOCKET_PATH" => nil,
      "SANDBOX_OP_ENVIRONMENT" => nil
    ).merge(extra)
  end

  def attach(extra_environment = {}, extra_args = [])
    Open3.capture3(environment(extra_environment), File.join(@repo, ".sandbox/bin/wt-attach"), IDENTIFIER, *extra_args,
                   chdir: @repo, stdin_data: "")
  end

  def env_arguments(argv)
    argv.each_cons(2).select { |flag, _| flag == "--env" }.map(&:last)
  end
end

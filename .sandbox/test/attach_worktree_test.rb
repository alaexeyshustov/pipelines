require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

# attach-worktree inside a Herdr pane: the agent runs in a container, so the
# pane's foreground process is podman and Herdr cannot see claude itself.
# HERDR_AGENT on the host-side podman command names the agent; it must not
# reach the container. The tests run the real script against a fake primary
# checkout, with podman and sandbox-network replaced by recorders. attach calls
# `sandbox-network load-credentials` (GH #268) before anything else: it reads the
# 1Password Environment, runs ensure, pushes the gateway's credentials and checks
# them, so a failure there must stop attach before any podman call.
class AttachWorktreeTest < Minitest::Test
  SANDBOX = File.expand_path("..", __dir__)
  IDENTIFIER = "GH-42".freeze
  CONTAINER = "pipelines-claude-matt-gh-42-fix-thing".freeze

  def setup
    @root = File.realpath(Dir.mktmpdir("attach-worktree-test"))
    @repo = File.join(@root, "repo")
    @home = File.join(@root, "home")
    @bin = File.join(@root, "bin")
    @podman_log = File.join(@root, "podman.log")
    @podman_state = File.join(@root, "podman-state.json")
    @network_log = File.join(@root, "network.log")
    build_primary
    build_stubs
    register_clone
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_launch_inside_herdr_names_the_agent_on_the_podman_command
    _, stderr, status = attach("HERDR_ENV" => "1")

    assert status.success?, stderr
    assert_equal "claude", podman_call("run").dig("env", "HERDR_AGENT")
  end

  def test_attach_inside_herdr_names_the_agent_on_the_podman_command
    attach("HERDR_ENV" => "1", "FAKE_PODMAN_STATUS_AFTER_RUN" => "running")

    _, stderr, status = attach("HERDR_ENV" => "1")

    assert status.success?, stderr
    assert_equal "claude", podman_call("attach").dig("env", "HERDR_AGENT")
  end

  def test_restart_inside_herdr_names_the_agent_on_the_podman_command
    attach("HERDR_ENV" => "1")

    _, stderr, status = attach("HERDR_ENV" => "1")

    assert status.success?, stderr
    assert_equal "claude", podman_call("start").dig("env", "HERDR_AGENT")
  end

  def test_outside_herdr_the_agent_is_not_named
    _, stderr, status = attach

    assert status.success?, stderr
    assert_nil podman_call("run").dig("env", "HERDR_AGENT")
  end

  # Herdr only reads the hint from the host process; inside the container it
  # would mean nothing, and no host variable reaches the box unasked.
  def test_herdr_variables_never_reach_the_container
    _, stderr, status = attach("HERDR_ENV" => "1", "HERDR_PANE_ID" => "w1:p1")

    assert status.success?, stderr
    forwarded = env_arguments(podman_call("run").fetch("argv"))
    assert_empty forwarded.grep(/\AHERDR_/), "Herdr variables were forwarded into the container: #{forwarded}"
  end

  # Without them podman -t gives the box TERM=xterm and no COLORTERM, and the
  # agent's TUI falls back to 16 colours.
  def test_terminal_capabilities_reach_the_container
    _, stderr, status = attach("TERM" => "xterm-256color", "COLORTERM" => "truecolor")

    assert status.success?, stderr
    forwarded = env_arguments(podman_call("run").fetch("argv"))
    assert_includes forwarded, "TERM=xterm-256color"
    assert_includes forwarded, "COLORTERM=truecolor"
  end

  def test_unset_or_dumb_terminal_capabilities_are_not_forwarded
    _, stderr, status = attach("TERM" => "dumb", "COLORTERM" => nil)

    assert status.success?, stderr
    forwarded = env_arguments(podman_call("run").fetch("argv"))
    assert_empty forwarded.grep(/\A(?:TERM|COLORTERM)\b/)
  end

  def test_pi_shorthand_selects_pi_profile_and_excludes_codex_auth
    FileUtils.mkdir_p(File.join(@home, ".codex"))
    File.write(File.join(@home, ".codex/auth.json"), "{}\n")

    _, stderr, status = attach({ "HERDR_ENV" => "1" }, [ "--pi" ])

    assert status.success?, stderr
    run = podman_call("run")
    assert_equal "pi", run.dig("env", "HERDR_AGENT")
    mounts = mount_arguments(run.fetch("argv"))
    assert mounts.any? { _1.include?("dst=/run/host-claude/oauth-token,ro") }, mounts.inspect
    refute mounts.any? { _1.include?("dst=/run/host-codex/auth.json") }, mounts.inspect
  end

  # R2/R3: one command does the 1Password read, ensure and the push, on every path, and nothing else calls ensure.
  def test_load_credentials_is_the_first_network_helper_call_on_the_launch_restart_and_running_paths
    { "launch" => nil, "restart" => {}, "attach" => { "FAKE_PODMAN_STATUS_AFTER_RUN" => "running" } }.each do |path, arrangement|
      FileUtils.rm_f([ @podman_state, @podman_log, @network_log ])
      attach(arrangement) if arrangement
      FileUtils.rm_f(@network_log)
      _, stderr, status = attach

      assert status.success?, "#{path}: #{stderr}"
      assert_equal "load-credentials", network_calls.first, "#{path}: #{network_calls}"
      refute_includes network_calls, "ensure", "#{path}: load-credentials replaces ensure"
      assert_equal 1, network_calls.count("load-credentials"), path
    end
  end

  def test_a_failed_load_credentials_stops_attach_before_any_podman_call_and_leaves_the_registry_alone
    _, stderr, status = attach("STUB_LOAD_STATUS" => "1")

    refute status.success?, stderr
    assert_equal [ "load-credentials" ], network_calls
    refute_path_exists @podman_log, "podman ran after a failed load-credentials"
    _, _, container = Open3.capture3(db_environment, File.join(@repo, ".sandbox/bin/db_helper"), "get_container_status", IDENTIFIER, "--profile=claude-matt")
    refute container.success?, "the container was registered before the credentials were loaded"
  end

  # The usage text is the only place the credential flow is explained at the terminal: sign in first, what is read,
  # what is pushed, and that agents get nothing.
  def test_help_explains_the_host_side_credential_flow_and_runs_nothing
    stdout, stderr, status = attach({}, [ "--help" ])

    assert status.success?, stderr
    [
      %(eval "$(op signin)"), "attach never signs in", "sandbox-network load-credentials",
      "SANDBOX_OP_ENVIRONMENT (default: pipelines)", "GH_TOKEN, OPENAI_API_KEY, MISTRAL_API_KEY",
      "Agents get no 1Password", "within 30 seconds", "empties its credentials until the next push"
    ].each { assert_includes stdout, _1 }
    refute_path_exists @network_log, "--help called sandbox-network"
    refute_path_exists @podman_log, "--help called podman"
  end

  def test_recreate_help_says_the_next_push_not_a_re_read_rotates_a_secret
    stdout, stderr, status = Open3.capture3(
      { "PATH" => "#{@bin}:#{ENV.fetch("PATH")}", "FAKE_PODMAN_LOG" => @podman_log },
      File.join(SANDBOX, "bin", "recreate-worktree"), "--help"
    )

    assert status.success?, stderr
    assert_includes stdout, "sandbox-network load-credentials"
    assert_includes stdout, "within 30 seconds"
    refute_match(/15 minutes|re-reads it/, stdout)
    refute_path_exists @podman_log, "--help called podman"
  end

  private

  def network_calls
    File.exist?(@network_log) ? File.readlines(@network_log, chomp: true).map { _1.split.first } : []
  end

  def build_primary
    _, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "init", "-q", "-b", "main", @repo)
    assert status.success?
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/bin"))
    %w[attach-worktree db_helper db_helper.rb].each do |file|
      FileUtils.cp(File.join(SANDBOX, "bin", file), File.join(@repo, ".sandbox/bin", file))
    end
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/profiles/lib"))
    FileUtils.cp_r(File.join(SANDBOX, "profiles/claude-matt"), File.join(@repo, ".sandbox/profiles/claude-matt"))
    FileUtils.cp_r(File.join(SANDBOX, "profiles/pi"), File.join(@repo, ".sandbox/profiles/pi"))
    File.write(File.join(@repo, ".sandbox/profiles/lib/session-common.sh"), "# stub\n")
    FileUtils.mkdir_p(File.join(@home, ".claude-container"))
    File.write(File.join(@home, ".claude-container/oauth-token"), "token\n")
  end

  def build_stubs
    FileUtils.mkdir_p(@bin)
    write_executable(File.join(@repo, ".sandbox/bin/sandbox-network"), <<~SH)
      #!/usr/bin/env bash
      echo "$*" >> "$FAKE_NETWORK_LOG"
      case "$1" in
        load-credentials) exit "${STUB_LOAD_STATUS:-0}" ;;
        ensure) exit 0 ;;
        fingerprint) printf '%064d\\n' 0 ;;
        run-agent) shift 2; exec podman run "$@" ;;
        *) exit 64 ;;
      esac
    SH
    write_executable(File.join(@bin, "podman"), <<~RUBY)
      #!/usr/bin/env ruby
      require "json"
      state_path = ENV.fetch("FAKE_PODMAN_STATE")
      File.open(ENV.fetch("FAKE_PODMAN_LOG"), "a") do |log|
        log.puts JSON.generate("argv" => ARGV, "env" => ENV.to_h.slice("HERDR_AGENT", "TERM", "COLORTERM"))
      end
      state = File.exist?(state_path) ? JSON.parse(File.read(state_path)) : nil
      case ARGV
      in ["image", "exists", *] then exit 0
      in ["container", "inspect", "--format", format, *]
        exit 125 unless state
        puts(format.include?("State.Status") ? state.fetch("status") : state.fetch("labels")[format[/"([^"]+)"/, 1]])
      in ["run", *arguments]
        labels = arguments.each_cons(2).select { |flag, _| flag == "--label" }.to_h { |_, label| label.split("=", 2) }
        status = ENV.fetch("FAKE_PODMAN_STATUS_AFTER_RUN", "exited")
        File.write(state_path, JSON.generate("status" => status, "labels" => labels))
      in ["attach" | "start", *] then nil
      in ["container", "stop" | "rm", *] then File.delete(state_path) if File.exist?(state_path)
      end
    RUBY
  end

  def register_clone
    clone = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")
    _, init_status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "init", "-q", "-b", "main", clone)
    assert init_status.success?
    _, stderr, status = Open3.capture3(db_environment, File.join(@repo, ".sandbox/bin/db_helper"),
                                       "register_worktree", IDENTIFIER, clone, "--ticket=#{IDENTIFIER}")
    assert status.success?, stderr
  end

  def db_environment
    { "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"), "DB_HELPER_REPO_ROOT" => @repo }
  end

  def attach(environment = {}, extra_args = [])
    base = db_environment.merge(
      "HOME" => @home,
      "PATH" => "#{@bin}:#{ENV.fetch("PATH")}",
      "FAKE_PODMAN_LOG" => @podman_log,
      "FAKE_PODMAN_STATE" => @podman_state,
      "FAKE_NETWORK_LOG" => @network_log,
      "TERM" => nil, "COLORTERM" => nil,
      "HERDR_ENV" => nil, "HERDR_AGENT" => nil, "HERDR_PANE_ID" => nil, "HERDR_SOCKET_PATH" => nil,
      "SANDBOX_OP_ENVIRONMENT" => nil
    )
    Open3.capture3(base.merge(environment), File.join(@repo, ".sandbox/bin/attach-worktree"), IDENTIFIER, *extra_args,
                   chdir: @repo, stdin_data: "")
  end

  # The last podman call with this subcommand.
  def podman_call(subcommand)
    calls = File.exist?(@podman_log) ? File.readlines(@podman_log).map { JSON.parse(_1) } : []
    calls.reverse.find { _1.fetch("argv").first == subcommand } || flunk("podman #{subcommand} never ran: #{calls}")
  end

  # The values of every --env argument.
  def env_arguments(argv)
    argv.each_cons(2).select { |flag, _| flag == "--env" }.map(&:last)
  end

  def mount_arguments(argv)
    argv.each_cons(2).select { |flag, _| flag == "--mount" }.map(&:last)
  end

  def write_executable(path, contents)
    File.write(path, contents)
    File.chmod(0o755, path)
  end
end

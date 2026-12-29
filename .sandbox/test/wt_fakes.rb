require "fileutils"
require "json"

# Named without *_test.rb so the test loop skips it. Test doubles for the
# host-side tools wt-init and wt-attach drive: podman (with per-container
# state), sandbox-network and sandbox-image.
#
# The fake podman keeps its state in FAKE_PODMAN_STATE and logs every call as a
# JSON line in FAKE_PODMAN_LOG ("argv", the terminal variables, stdin of
# non-interactive execs). In-container commands:
#   exec ... sandbox-setup       sets the ready marker, or fails the step named
#                                 by FAKE_SETUP_FAIL (exit 1, step on stderr)
#   exec ... <path of the marker> exit status says whether the marker is set
#   exec ... sh|bash|cat|test|... run locally in --workdir (the clone is
#                                 bind-mounted at its host path in a real box)
#   exec ... anything else       logged, exit 0
# `start` and `run` clear the marker, as the entrypoint does.
module WtFakes
  READY_MARKER = "/var/lib/pipelines-sandbox/ready".freeze
  EGRESS_LABEL = "io.pipelines.sandbox.egress".freeze
  LAUNCH_LABEL = "io.pipelines.sandbox.launch-config".freeze

  module_function

  def write_executable(path, contents)
    File.write(path, contents)
    File.chmod(0o755, path)
  end

  def podman_source
    <<~'RUBY'
      #!/usr/bin/env ruby
      require "json"
      require "open3"
      marker = "/var/lib/pipelines-sandbox/ready"
      state_path = ENV.fetch("FAKE_PODMAN_STATE")
      state = File.exist?(state_path) ? JSON.parse(File.read(state_path)) : { "containers" => {} }
      save = -> { File.write(state_path, JSON.generate(state)) }
      containers = state.fetch("containers")
      args = ARGV.dup
      args.shift if args.first == "container"
      log = ->(extra = {}) do
        if (timeline = ENV["STUB_TOOL_LOG"])
          File.open(timeline, "a") { _1.puts ["podman", Dir.pwd, ARGV.join(" ")].join("\t") }
        end
        File.open(ENV.fetch("FAKE_PODMAN_LOG"), "a") do |file|
          file.puts JSON.generate({ "argv" => ARGV, "env" => ENV.to_h.slice("HERDR_AGENT", "TERM", "COLORTERM") }.merge(extra))
        end
      end
      value_flags = %w[--workdir -w --env -e --user -u --env-file]
      case args.first
      when "image"
        log.call
        exit(ENV["FAKE_IMAGE_MISSING"] == "1" && !File.exist?(ENV.fetch("FAKE_IMAGE_BUILT", "/nonexistent")) ? 1 : 0)
      when "inspect"
        log.call
        format = args[args.index("--format") + 1]
        container = containers[args.last] or exit 125
        puts(format.include?("State.Status") ? container.fetch("status") : container.fetch("labels")[format[/"([^"]+)"/, 1]].to_s)
      when "run"
        log.call
        rest = args.drop(1)
        boundary = rest.index("--") || rest.size
        options = rest.first(boundary)
        name = options[options.index("--name") + 1]
        labels = options.each_cons(2).select { |flag, _| flag == "--label" }.to_h { |_, label| label.split("=", 2) }
        containers[name] = { "status" => options.include?("--detach") ? "running" : "exited", "labels" => labels, "ready" => false }
        save.call
      when "start"
        log.call
        container = containers[args.last] or exit 125
        container.merge!("status" => "running", "ready" => false)
        save.call
      when "stop"
        log.call
        containers[args.last]&.store("status", "exited")
        save.call
      when "rm"
        log.call
        args.drop(1).reject { _1.start_with?("-") || _1.match?(/\A\d+\z/) }.each { containers.delete(_1) }
        save.call
      when "exec"
        rest = args.drop(1)
        workdir = nil
        until rest.empty?
          flag = rest.first
          break unless flag.start_with?("-")
          rest.shift
          if value_flags.include?(flag)
            value = rest.shift
            workdir = value if %w[--workdir -w].include?(flag)
          end
        end
        name = rest.shift
        command = rest
        interactive_session = command.first.to_s.match?(/\A(?:claude-session|pi-session|sandbox-shell)\z/)
        stdin = $stdin.tty? || interactive_session ? "" : $stdin.read.to_s
        log.call("stdin" => stdin)
        container = containers[name] or exit 125
        joined = command.join(" ")
        if joined.include?(marker)
          exit(container["ready"] ? 0 : 1)
        elsif command.first == "sandbox-setup"
          if (failing = ENV["FAKE_SETUP_FAIL"]) && !failing.empty?
            warn "sandbox-setup: step #{failing} failed (log: /var/log/sandbox-setup.log)"
            exit 1
          end
          puts "Login: dev@example.com / password"
          container["ready"] = true
          save.call
        elsif %w[sh bash cat test mkdir tee grep rm printf].include?(command.first)
          output, status = Open3.capture2e(*command, chdir: workdir || Dir.pwd, stdin_data: stdin)
          print output
          exit status.exitstatus
        end
      else
        log.call
      end
    RUBY
  end

  def sandbox_network_source
    <<~'SH'
      #!/usr/bin/env bash
      echo "$*" >> "$FAKE_NETWORK_LOG"
      [[ -z "${STUB_TOOL_LOG:-}" ]] || printf 'sandbox-network\t%s\t%s\n' "$(pwd -P)" "$*" >> "$STUB_TOOL_LOG"
      case "$1" in
        load-credentials) exit "${STUB_LOAD_STATUS:-0}" ;;
        ensure) exit 0 ;;
        fingerprint) printf '%s\n' "${FAKE_AGENT_FINGERPRINT:-0000000000000000000000000000000000000000000000000000000000000000}" ;;
        run-agent) name="$2"; shift 2; exec podman run --name "$name" "$@" ;;
        *) exit 64 ;;
      esac
    SH
  end

  # `tag` prints the full image reference; `build` marks it built.
  def sandbox_image_source
    <<~'SH'
      #!/usr/bin/env bash
      printf 'sandbox-image\t%s\t%s\n' "$(pwd -P)" "$*" >> "$STUB_TOOL_LOG"
      case "$1" in
        tag) printf 'pipelines-dev-agent-amd64:%064d\n' 1 ;;
        build) touch "$FAKE_IMAGE_BUILT"; exit "${FAKE_BUILD_STATUS:-0}" ;;
        *) exit 64 ;;
      esac
    SH
  end

  # Copies a toolkit script into a fixture primary. A script that does not exist
  # yet is replaced by one that exits 127, so the tests fail on behaviour, not on setup.
  def copy_script(source, destination)
    if File.exist?(source)
      FileUtils.cp(source, destination)
    else
      write_executable(destination, "#!/usr/bin/env bash\necho \"missing script: #{File.basename(source)}\" >&2\nexit 127\n")
    end
  end

  def install_podman(dir)
    FileUtils.mkdir_p(dir)
    write_executable(File.join(dir, "podman"), podman_source)
  end

  def calls(log)
    File.exist?(log) ? File.readlines(log).map { JSON.parse(_1) } : []
  end
end

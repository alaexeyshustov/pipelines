require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "wt_fakes"

# The one dev image (claude + pi, gems and node modules baked in) and the scripts that run inside its box.
# Everything under .sandbox/profiles/dev/ is static text here; sandbox-image runs against a fixture primary.
class SandboxImageTest < Minitest::Test
  SANDBOX = File.expand_path("..", __dir__)
  DEV = File.join(SANDBOX, "profiles", "dev")
  REPO_ROOT = File.expand_path("..", SANDBOX)
  LOCKFILES = %w[Gemfile Gemfile.lock package.json pnpm-lock.yaml pnpm-workspace.yaml].freeze
  IMAGE = /\Apipelines-dev-agent-amd64:\h{64}\z/

  def setup
    @root = File.realpath(Dir.mktmpdir("sandbox-image-test"))
    @repo = File.join(@root, "repo")
    @bin = File.join(@root, "bin")
    @podman_log = File.join(@root, "podman.log")
    build_primary
    build_podman
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  # ---- sandbox-image tag ----

  def test_tag_is_the_dev_image_reference_with_a_content_hash
    stdout, stderr, status = image("tag")

    assert status.success?, stderr
    assert_match IMAGE, stdout.strip
  end

  # Lockfile drift is absorbed by the setup's install, not by rebuilding the image on every dependency bump.
  def test_the_tag_ignores_every_copy_of_the_lockfiles
    before = image("tag").first
    assert_match IMAGE, before.strip

    LOCKFILES.each { File.write(File.join(@repo, _1), "working tree edit\n") }
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/worktrees/gh-1"))
    File.write(File.join(@repo, ".sandbox/worktrees/gh-1/Gemfile.lock"), "a clone's copy\n")
    advance_origin_main({ "Gemfile.lock" => "origin moved\n", "package.json" => %({"packageManager":"pnpm@12.0.0"}\n) })

    assert_equal before, image("tag").first
  end

  def test_the_tag_follows_the_dev_profile_and_the_shared_library
    before = image("tag").first

    File.write(File.join(@repo, ".sandbox/profiles/dev/Containerfile"), "FROM scratch\n# changed\n")
    changed_profile = image("tag").first
    File.write(File.join(@repo, ".sandbox/profiles/lib/session-common.sh"), "# changed\n")
    changed_lib = image("tag").first

    refute_equal before, changed_profile
    refute_equal changed_profile, changed_lib
  end

  # ---- sandbox-image build ----

  def test_build_targets_amd64_and_the_tag_it_printed
    tag = image("tag").first.strip

    _, stderr, status = image("build")

    assert status.success?, stderr
    argv = podman_builds.fetch(0).fetch("argv")
    assert_equal "build", argv.first
    assert_equal "linux/amd64", option(argv, "--platform")
    assert_equal tag, option(argv, "--tag")
    assert_equal File.join(@repo, ".sandbox/profiles/dev/Containerfile"), option(argv, "--file")
    assert_equal File.join(@repo, ".sandbox/profiles/dev"), argv.last, "the dev profile is the context"
  end

  def test_build_passes_the_shared_library_and_exactly_the_five_dependency_files_from_origin_main
    LOCKFILES.each { File.write(File.join(@repo, _1), "working tree\n") }

    _, stderr, status = image("build")

    assert status.success?, stderr
    build = podman_builds.fetch(0)
    contexts = build.fetch("argv").each_cons(2).select { |flag, _| flag == "--build-context" }.to_h { _2.split("=", 2) }
    assert_equal File.join(@repo, ".sandbox/profiles/lib"), contexts.fetch("lib")
    assert_equal LOCKFILES.sort, build.fetch("deps").keys.sort
    LOCKFILES.each { |file| assert_equal "origin #{file}\n", build.fetch("deps").fetch(file), "#{file} must come from origin/main" }
  end

  def test_build_uses_the_layer_cache_unless_told_otherwise
    image("build")
    image("build", "--no-cache")

    plain, uncached = podman_builds.map { _1.fetch("argv") }
    refute_includes plain, "--no-cache"
    assert_includes uncached, "--no-cache"
  end

  def test_build_without_origin_main_fails_before_podman_builds_anything
    system("git", "-C", @repo, "update-ref", "-d", "refs/remotes/origin/main", out: File::NULL, err: File::NULL)

    _, stderr, status = image("build")

    refute status.success?
    assert_includes stderr, "origin/main"
    assert_empty podman_builds
  end

  def test_build_fails_when_a_dependency_file_is_missing_on_origin_main
    advance_origin_main({}, remove: "pnpm-workspace.yaml")

    _, stderr, status = image("build")

    refute status.success?
    assert_includes stderr, "pnpm-workspace.yaml"
    assert_empty podman_builds
  end

  def test_an_unknown_subcommand_is_a_usage_error
    _, stderr, status = image("bake")

    assert_equal 2, status.exitstatus
    assert_match(/Usage/, stderr)
  end

  # ---- the dev profile on disk ----

  def test_the_per_agent_profiles_are_gone_and_the_shared_library_stays
    refute_path_exists File.join(SANDBOX, "profiles", "claude-matt")
    refute_path_exists File.join(SANDBOX, "profiles", "pi")
    assert_path_exists File.join(SANDBOX, "profiles", "lib", "session-common.sh")
    assert_path_exists File.join(DEV, "Containerfile")
  end

  def test_the_image_starts_with_the_entrypoint_not_with_an_agent
    assert_match(/^ENTRYPOINT \[?"?\/usr\/local\/bin\/sandbox-entrypoint/, containerfile)
    refute_match(/^ENTRYPOINT.*(?:claude-session|pi-session)/, containerfile)
  end

  def test_the_image_has_both_agents_and_the_toolchain
    text = containerfile

    assert_includes text, "@anthropic-ai/claude-code"
    assert_includes text, "@earendil-works/pi-coding-agent"
    %w[ripgrep chromium gh git jq procps sqlite3 tmux util-linux libsqlite3-dev].each { assert_match(/^\s+#{_1}\b/, text, _1) }
    assert_includes text, "rtk"
    assert_match(/APT::Sandbox::User/, text)
  end

  def test_the_claude_hardening_and_skills_are_kept
    text = containerfile

    assert_match(%r{claude/managed-settings\.json\s+/etc/claude-code/managed-settings\.json}, text)
    assert_match(%r{claude/hooks/guard-bash\s+/usr/local/lib/claude-hooks/guard-bash}, text)
    assert_match(%r{skills/mattpocock/engineering\s+/opt/claude-skills/mattpocock/engineering}, text)
    assert_match(%r{skills/mattpocock/productivity\s+/opt/claude-skills/mattpocock/productivity}, text)
  end

  def test_the_pi_extensions_and_settings_are_baked_in
    text = containerfile

    assert_includes text, "/opt/pi-agent"
    assert_match(/pi install/, text)
    assert_match(%r{settings\.json\s+/opt/pi-agent/settings\.json}, text)
    assert_match(%r{pi-router\.json\s+/opt/pi-agent/pi-router\.json}, text)
    %w[settings.json pi-router.json].each { assert_path_exists File.join(DEV, _1) }
  end

  def test_the_scripts_are_installed_executable_next_to_the_shared_library
    text = containerfile

    %w[sandbox-entrypoint sandbox-setup sandbox-server sandbox-shell claude-session pi-session].each do |script|
      assert_path_exists File.join(DEV, script)
      assert_match(%r{^COPY .*--chmod=0?755.* #{script}\s+/usr/local/bin/#{script}\s*$|^RUN .*chmod .*/usr/local/bin/#{script}}, text, script)
    end
    assert_match(%r{session-common\.sh\s+/usr/local/lib/session-common\.sh}, text)
  end

  def test_gems_are_installed_into_the_bundle_path_from_the_lockfiles_in_the_deps_context
    text = containerfile

    assert_match(/^ENV\b.*BUNDLE_PATH=\/bundle|^\s+BUNDLE_PATH=\/bundle/, text)
    assert_match(/--from=deps\s+Gemfile\b|COPY\s+--from=deps/, text)
    assert_match(/bundle install/, text)
    assert_includes text, ".pipelines-gemfile-lock.sha256", "the marker setup's top-up compares against"
  end

  # rubydex (via archspec) is in Gemfile.lock, so the baked bundle carries it at the app's version (GH #341).
  def test_rubydex_comes_from_the_bundle_not_a_separate_gem_install
    text = containerfile

    refute_match(/gem install rubydex/, text)
    refute_includes text, "RUBYDEX_VERSION"
    assert_match(/^    rubydex \(\d/, File.read(File.join(REPO_ROOT, "Gemfile.lock")))
  end

  # The box's clone carries the repo's .mcp.json, so its agents get the same server as a local session.
  def test_the_project_mcp_server_runs_the_bundled_rdx
    server = JSON.parse(File.read(File.join(REPO_ROOT, ".mcp.json"))).dig("mcpServers", "rubydex")

    assert_equal "bundle", server["command"]
    assert_equal %w[exec rdx mcp], server["args"]
  end

  # rubydex 0.4.4 on x86_64-linux (the box) aborts indexing on an RBS method name in backticks, and the
  # downloaded RBS collection has several, so the MCP server dies before listing its tools (GH #341).
  def test_the_rubydex_index_skips_the_downloaded_rbs_collection
    exclude = File.read(File.join(REPO_ROOT, "rubydex.toml"))[/^exclude = \[(.*)\]$/, 1]

    assert exclude, "rubydex.toml has no [graph] exclude list"
    assert_includes exclude.scan(/"([^"]+)"/).flatten, ".gem_rbs_collection"
  end

  # pi-mcp-adapter skips unapproved project servers; nobody is there to answer its prompt in a box.
  def test_every_pi_launch_starts_the_project_mcp_servers_without_a_prompt
    launches = script("pi-session").lines.grep(/^\s*exec pi\b/)

    refute_empty launches
    launches.each { assert_includes _1, "--mcp-project-servers allow" }
  end

  def test_pnpm_comes_from_the_package_json_and_the_store_is_fetched_into_the_image
    text = containerfile

    assert_includes text, "packageManager"
    refute_match(/PNPM_VERSION=11\.12\.0/, text, "the version is read from package.json, not pinned a second time")
    assert_match(/pnpm fetch/, text)
    assert_includes text, "/opt/pnpm-store"
  end

  def test_the_trust_proxy_and_store_environment_is_fixed_in_the_image
    text = containerfile

    %w[
      SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
      REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt BUNDLE_SSL_CA_CERT=/etc/ssl/certs/ca-certificates.crt
      GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt NODE_EXTRA_CA_CERTS=/run/sandbox-ca.crt NODE_USE_ENV_PROXY=1
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 npm_config_store_dir=/opt/pnpm-store pnpm_config_store_dir=/opt/pnpm-store
      CLAUDE_CONFIG_DIR=/root/.claude PI_CODING_AGENT_DIR=/root/.pi/agent BROWSER_PATH=/usr/bin/chromium
    ].each { assert_includes text, _1 }
  end

  # ---- sandbox-entrypoint ----

  def test_the_entrypoint_trusts_the_ca_and_stays_alive
    source = script("sandbox-entrypoint")

    assert_match(/update-ca-certificates|configure_sandbox_ca/, source)
    assert_includes source, "HTTPS_PROXY"
    assert_match(/exec (?:sleep|tail)/, source, "PID 1 stays up and --init reaps")
  end

  # A setup exec can arrive while the entrypoint is still trusting the gateway CA (update-ca-certificates
  # takes seconds under Rosetta); the entrypoint marks the end of that with a "booted" marker on the per-boot
  # tmpfs (wt-init mounts it), so no marker of a previous boot is ever visible after a `podman start`.
  def test_the_entrypoint_marks_the_box_booted_only_after_trusting_the_ca
    source = script("sandbox-entrypoint")
    trust = source.index(/^configure_sandbox_ca/) or flunk("the CA is not trusted")
    booted = source.index(%r{^: > /run/pipelines-sandbox/booted|^touch /run/pipelines-sandbox/booted}) or flunk("the booted marker is never written")

    assert_operator trust, :<, booted
  end

  # The per-boot state (markers, locks, pidfile) is on the tmpfs, never on the container layer.
  def test_the_per_boot_state_is_on_the_run_tmpfs
    %w[sandbox-entrypoint sandbox-setup sandbox-server].each do |name|
      refute_includes script(name), "/var/lib/pipelines-sandbox", name
    end
    assert_includes script("sandbox-setup"), "SANDBOX_STATE_DIR:-/run/pipelines-sandbox"
    %w[wt-init wt-attach].each do |name|
      assert_includes File.read(File.join(SANDBOX, "bin", name)), "ready_marker=/run/pipelines-sandbox/ready", name
    end
  end

  # ---- sandbox-server ----

  def test_the_server_is_a_singleton_restart_loop_around_bin_rails_server
    source = script("sandbox-server")

    assert_match(/flock -n/, source)
    assert_match(%r{bin/rails server}, source)
    assert_match(/-b 0\.0\.0\.0/, source)
    assert_match(/-p 3000/, source)
    assert_match(/while\b/, source)
    assert_match(/sleep\b/, source, "the loop backs off")
    assert_includes source, "log/sandbox-server.log"
    refute_match(%r{bin/jobs|bin/dev|tailwindcss:watch|Procfile}, source, "bin/rails server only")
  end

  def test_the_server_pidfile_lives_outside_the_clone
    pidfile = script("sandbox-server")[/PIDFILE=["']?([^\s"']+)|--pid(?:file)?[= ]["']?([^\s"']+)|-P ["']?([^\s"']+)/, 0].to_s

    refute_empty pidfile, "the server must be started with an explicit pidfile"
    assert_match(%r{(?:/run/|/var/run/|/var/lib/|/tmp/)}, pidfile)
    refute_match(/tmp\/pids|SANDBOX_WORKSPACE|\$PWD/, pidfile, "a pidfile in the clone would survive into the next boot")
  end

  # The editor terminal looks like the user's own: zsh with oh-my-zsh (robbyrussell, git plugin) and autosuggestions.
  def test_the_shell_for_the_editor_terminal_is_a_login_zsh_with_the_image_zshrc
    tools = File.join(@root, "shell-tools")
    workspace = File.join(@root, "shell-workspace")
    FileUtils.mkdir_p([ tools, workspace ])
    WtFakes.write_executable(File.join(tools, "zsh"), %(#!/usr/bin/env bash\nprintf 'zdotdir=%s pwd=%s args=%s\\n' "$ZDOTDIR" "$PWD" "$*"\n))
    script("sandbox-shell")

    stdout, stderr, status = Open3.capture3({ "PATH" => "#{tools}:#{ENV.fetch("PATH")}", "SANDBOX_WORKSPACE" => workspace },
                                            File.join(DEV, "sandbox-shell"))

    assert status.success?, stderr
    assert_equal "zdotdir=/opt/sandbox-zsh pwd=#{File.realpath(workspace)} args=-l\n", stdout
  end

  def test_the_image_installs_zsh_autosuggestions_and_a_pinned_oh_my_zsh
    assert_match(/^\s+zsh \\$/, containerfile)
    assert_match(/^\s+zsh-autosuggestions \\$/, containerfile)
    assert_match(/^ARG OH_MY_ZSH_COMMIT=\h{40}$/, containerfile, "oh-my-zsh is pinned to a commit")
    assert_includes containerfile, "/opt/oh-my-zsh"
    assert_match(%r{^COPY zshrc /opt/sandbox-zsh/\.zshrc$}, containerfile)
  end

  def test_the_image_zshrc_matches_the_users_prompt
    zshrc = File.read(File.join(DEV, "zshrc"))

    assert_includes zshrc, 'export ZSH=/opt/oh-my-zsh'
    assert_includes zshrc, 'ZSH_THEME="robbyrussell"'
    assert_match(/^plugins=\(git\)$/, zshrc)
    assert_includes zshrc, "source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh"
    assert_match(/DISABLE_AUTO_UPDATE=(?:"true"|true)/, zshrc, "no update check against the network from the box")
    assert_match(/HISTFILE=.*\$HOME/, zshrc, "history persists on the home volume")
  end

  # ---- sandbox-setup ----

  def test_the_setup_runs_once_under_a_lock_and_names_each_step
    source = script("sandbox-setup")

    assert_match(/flock/, source)
    assert_match(/^\S*step\S*\(\)|\bstep\b/, source, "each step reports its name")
    assert_match(/exit 1|exit "?\$/, source)
  end

  def test_the_setup_installs_dependencies_hooks_rbs_and_builds_assets_once
    source = script("sandbox-setup")

    assert_match(/install_pnpm_dependencies|pnpm install/, source)
    assert_match(/install_bundle_dependencies|bundle install/, source)
    assert_includes source, "configure_git_hooks"
    assert_includes source, "install_rbs_collection"
    assert_includes source, "pnpm run build"
    assert_includes source, "tailwindcss:build"
    refute_match(/tailwindcss:watch|bin\/jobs|bin\/dev|db:test:prepare/, source)
  end

  def test_the_setup_seeds_a_fresh_database_with_the_one_shared_login_in_a_single_boot
    source = script("sandbox-setup")

    assert_match(/ADMIN_EMAIL=dev@example\.com\b/, source)
    assert_match(/ADMIN_PASSWORD=\S+/, source)
    assert_match(%r{bin/rails db:prepare users:upsert}, source, "one rails boot creates, migrates, seeds and creates the user")
  end

  def test_the_setup_starts_the_server_waits_for_up_and_only_then_marks_ready
    source = script("sandbox-setup")
    server = source.index("sandbox-server") or flunk("the setup never starts sandbox-server")
    up = source.index("/up") or flunk("the setup never waits for /up")
    ready = source.rindex(/ready/) or flunk("no ready marker")

    assert_operator server, :<, up
    assert_operator up, :<, ready
  end

  def test_the_setup_succeeds_in_order_prints_the_login_and_writes_the_ready_marker
    run = run_setup

    assert run.fetch(:status).success?, run.fetch(:stderr)
    calls = run.fetch(:calls)
    steps = [ /pnpm install/, /bundle install|bundle check/, /db:prepare users:upsert/, /pnpm run build/, /tailwindcss:build/, /\Asandbox-server/, /\Acurl .*\/up/ ]
    indexes = steps.map { |step| calls.index { _1.match?(step) } || flunk("never ran #{step}: #{calls}") }
    assert_equal indexes.sort, indexes, "wrong order: #{calls}"
    assert_includes run.fetch(:stdout), "dev@example.com"
    assert_path_exists run.fetch(:ready)
    assert_includes run.fetch(:rails_environment), "ADMIN_EMAIL=dev@example.com"
    assert_includes run.fetch(:rails_environment), "ADMIN_PASSWORD="
  end

  def test_a_failing_step_stops_the_setup_names_the_step_and_leaves_the_marker_unset
    {
      "db:prepare" => { "FAKE_RAILS_FAIL" => "db:prepare" },
      "pnpm run build" => { "FAKE_PNPM_FAIL" => "run build" },
      "tailwindcss:build" => { "FAKE_RAILS_FAIL" => "tailwindcss:build" }
    }.each do |step, failure|
      run = run_setup(failure)

      refute run.fetch(:status).success?, step
      assert_includes run.fetch(:stdout) + run.fetch(:stderr), step.split.last, "the error names the step: #{step}"
      refute_path_exists run.fetch(:ready), step
      assert_empty run.fetch(:calls).grep(/\Asandbox-server|\Acurl/), "#{step}: the server must not start after a failed step"
    end
  end

  # The forever-running server inheriting the setup lock would hold it until the box stops: a second setup
  # (a retry after a failed /up, a second wt-init) would wait out the lock and fail.
  def test_the_server_does_not_inherit_the_setup_lock
    run = run_setup

    assert run.fetch(:status).success?, run.fetch(:stderr)
    assert_includes run.fetch(:calls), "sandbox-server --background"
    assert_empty run.fetch(:calls).grep(/holds fd 8/)
  end

  # Any terminal of the box (an editor's included, which runs no agent session) can fetch and push.
  def test_the_setup_routes_github_over_https
    run = run_setup("GH_TOKEN" => "phantom")

    assert run.fetch(:status).success?, run.fetch(:stderr)
    calls = run.fetch(:calls)
    assert_includes calls, "gh auth setup-git --hostname github.com"
    assert_includes calls, "git config --global url.https://github.com/.insteadOf git@github.com:"
  end

  def test_a_failing_pnpm_install_and_a_failing_hook_setup_both_fail_fast
    run = run_setup("FAKE_PNPM_FAIL" => "install")

    refute run.fetch(:status).success?
    assert_empty run.fetch(:calls).grep(/db:prepare/), "nothing after the failed install"
    refute_path_exists run.fetch(:ready)
  end

  def test_the_setup_waits_for_the_box_to_finish_booting_before_any_network_step
    run = run_setup({ "SANDBOX_BOOT_TIMEOUT" => "1" }, false)

    refute run.fetch(:status).success?
    assert_includes run.fetch(:stderr), "gateway CA", "the error names the step"
    assert_empty run.fetch(:calls), "nothing runs before the box trusts the gateway CA"
    refute_path_exists run.fetch(:ready)
  end

  # podman builds OCI images, which ignore SHELL, so every RUN goes through /bin/sh (dash in the Debian base).
  # session-common.sh is a bash script (`set -o pipefail`, `[[ =~ ]]`): dash fails to source it.
  def test_build_steps_source_session_common_through_bash
    steps = containerfile.gsub(/\\\n/, " ").lines.grep(/\ARUN\b.*session-common\.sh/)

    refute_empty steps, "the gem step sources session-common.sh for dependency_fingerprint"
    steps.each do |step|
      assert_match(/\bbash\s+(?:-\w+\s+)*-c\s+(['"])[^'"]*session-common\.sh[^'"]*\1/, step, "sourced outside bash: #{step}")
    end
  end

  private

  def containerfile
    path = File.join(DEV, "Containerfile")
    assert File.file?(path), "#{path} does not exist yet"
    File.read(path)
  end

  def script(name)
    path = File.join(DEV, name)
    assert File.file?(path), "#{path} does not exist yet"
    File.read(path)
  end

  # ---- fixtures ----

  def build_primary
    git(@root, "init", "-q", "-b", "main", @repo)
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/bin"))
    WtFakes.copy_script(File.join(SANDBOX, "bin/sandbox-image"), File.join(@repo, ".sandbox/bin/sandbox-image"))
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/profiles/dev"))
    FileUtils.mkdir_p(File.join(@repo, ".sandbox/profiles/lib"))
    if File.directory?(DEV)
      FileUtils.cp_r(File.join(DEV, "."), File.join(@repo, ".sandbox/profiles/dev"))
    else
      File.write(File.join(@repo, ".sandbox/profiles/dev/Containerfile"), "FROM scratch\n")
    end
    File.write(File.join(@repo, ".sandbox/profiles/lib/session-common.sh"), "# lib\n")
    LOCKFILES.each { File.write(File.join(@repo, _1), "origin #{_1}\n") }
    git(@repo, "add", *LOCKFILES)
    git(@repo, "commit", "-q", "-m", "lockfiles")
    git(@repo, "update-ref", "refs/remotes/origin/main", "HEAD")
  end

  def advance_origin_main(files, remove: nil)
    files.each { |name, contents| File.write(File.join(@repo, name), contents) }
    git(@repo, "rm", "-q", "--cached", remove) if remove
    git(@repo, "add", *files.keys) unless files.empty?
    git(@repo, "commit", "-q", "-m", "origin moves", "--allow-empty")
    git(@repo, "update-ref", "refs/remotes/origin/main", "HEAD")
    git(@repo, "reset", "-q", "--hard", "HEAD") unless files.empty? && remove.nil?
  end

  # Records the build argv and a snapshot of the deps context, which is a temp directory the script removes.
  def build_podman
    FileUtils.mkdir_p(@bin)
    WtFakes.write_executable(File.join(@bin, "podman"), <<~'RUBY')
      #!/usr/bin/env ruby
      require "json"
      argv = ARGV.dup
      if argv.first == "build"
        deps = argv.each_cons(2).find { |flag, value| flag == "--build-context" && value.start_with?("deps=") }&.last&.delete_prefix("deps=")
        snapshot = deps && Dir.exist?(deps) ? Dir.children(deps).to_h { [_1, File.read(File.join(deps, _1))] } : {}
        File.open(ENV.fetch("FAKE_PODMAN_LOG"), "a") { _1.puts JSON.generate("argv" => argv, "deps" => snapshot) }
      end
    RUBY
  end

  def image(*arguments)
    Open3.capture3({ "PATH" => "#{@bin}:#{ENV.fetch("PATH")}", "FAKE_PODMAN_LOG" => @podman_log, "GIT_CONFIG_GLOBAL" => File::NULL },
                   File.join(@repo, ".sandbox/bin/sandbox-image"), *arguments, chdir: @repo)
  end

  def podman_builds
    File.exist?(@podman_log) ? File.readlines(@podman_log).map { JSON.parse(_1) } : []
  end

  def option(argv, flag) = argv[argv.index(flag) + 1]

  def git(directory, *arguments)
    output, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "-c", "user.name=t", "-c", "user.email=t@example.com", *arguments, chdir: directory)
    raise "git #{arguments.join(" ")} failed: #{output}" unless status.success?

    output
  end

  # ---- running sandbox-setup against stubbed tools ----
  #
  # Contract for the host test: the script reads SANDBOX_WORKSPACE (the clone), SANDBOX_LIB_DIR (where
  # session-common.sh lives; /usr/local/lib in the image) and SANDBOX_STATE_DIR (the per-boot tmpfs /run/pipelines-sandbox in the image).

  def run_setup(extra = {}, booted = true)
    path = File.join(DEV, "sandbox-setup")
    assert File.file?(path), "#{path} does not exist yet"
    workspace = File.join(@root, "workspace")
    state = File.join(@root, "state")
    tools = File.join(@root, "tools")
    log = File.join(@root, "setup-calls.log")
    FileUtils.mkdir_p([ File.join(workspace, "bin"), File.join(workspace, "node_modules/.bin"), state, tools ])
    File.write(File.join(workspace, "package.json"), "{}\n")
    write_setup_stubs(tools, workspace)
    FileUtils.touch(File.join(state, "booted")) if booted
    stdout, stderr, status = Open3.capture3(
      {
        "PATH" => "#{tools}:#{ENV.fetch("PATH")}", "SANDBOX_WORKSPACE" => workspace, "SANDBOX_STATE_DIR" => state,
        "SANDBOX_LIB_DIR" => File.join(SANDBOX, "profiles/lib"), "FAKE_SETUP_LOG" => log, "HOME" => @root
      }.merge(extra),
      path, chdir: workspace
    )
    calls = File.exist?(log) ? File.readlines(log, chomp: true) : []
    {
      stdout: stdout, stderr: stderr, status: status, calls: calls, ready: File.join(state, "ready"),
      rails_environment: File.exist?("#{log}.env") ? File.read("#{log}.env") : ""
    }
  end

  def write_setup_stubs(tools, workspace)
    logger = %(printf '%s\\n' "$(basename "$0") $*" >> "$FAKE_SETUP_LOG"\n)
    {
      "pnpm" => logger + %([[ -z "${FAKE_PNPM_FAIL:-}" || "$*" != *"$FAKE_PNPM_FAIL"* ]] || { echo "pnpm failed" >&2; exit 1; }\n),
      "bundle" => logger,
      "git" => logger,
      "curl" => logger,
      # The setup lock is FD 8; the server runs forever, so it must not inherit it.
      "sandbox-server" => logger + %([[ ! -e /dev/fd/8 ]] || printf 'sandbox-server holds fd 8\n' >> "$FAKE_SETUP_LOG"\n),
      "gh" => logger,
      "flock" => <<~'SH'
        while [[ "${1:-}" == -* ]]; do case "$1" in -w|-E) shift 2 ;; *) shift ;; esac; done
        [[ "${1:-}" =~ ^[0-9]+$ ]] && exit 0
        shift
        [[ $# -eq 0 ]] || exec "$@"
      SH
    }.each { |name, body| WtFakes.write_executable(File.join(tools, name), "#!/usr/bin/env bash\n#{body}") }
    WtFakes.write_executable(File.join(workspace, "bin/rails"), <<~'SH')
      #!/usr/bin/env bash
      printf '%s\n' "rails $*" >> "$FAKE_SETUP_LOG"
      printf 'ADMIN_EMAIL=%s ADMIN_PASSWORD=%s\n' "${ADMIN_EMAIL:-}" "${ADMIN_PASSWORD:+set}" >> "$FAKE_SETUP_LOG.env"
      [[ -z "${FAKE_RAILS_FAIL:-}" || "$*" != *"$FAKE_RAILS_FAIL"* ]] || { echo "rails failed" >&2; exit 1; }
    SH
  end
end

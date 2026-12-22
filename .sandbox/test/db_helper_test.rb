require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "shellwords"
require "sqlite3"
require "tmpdir"
require_relative "sandbox_fixtures"

module DbHelperTestSupport
  DB_HELPER = File.expand_path("../bin/db_helper", __dir__)
  ATTACH_WORKTREE = File.expand_path("../bin/attach-worktree", __dir__)
  RECREATE_WORKTREE = File.expand_path("../bin/recreate-worktree", __dir__)
  SANDBOX_NETWORK = File.expand_path("../bin/sandbox-network", __dir__)
  STUB_BIN = File.expand_path("support", __dir__)

  GIT_ENVIRONMENT = { "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL }.freeze
  FIXTURE_IDENTITY = %w[-c user.name=fixture -c user.email=fixture@example.com].freeze

  def setup
    @temporary_directory = File.realpath(Dir.mktmpdir("db-helper-test"))
    @database_path = File.join(@temporary_directory, "sandbox.sqlite")
    @home_directory = File.join(@temporary_directory, "home")
    FileUtils.mkdir_p(File.join(@home_directory, ".claude-container"))
    File.write(File.join(@home_directory, ".claude-container", "oauth-token"), "token")
    # What the user supplies once: the egress CA and the 1Password service-account token.
    @sandbox_state = SandboxFixtures.install(@home_directory)
    @podman_state = File.join(@temporary_directory, "podman-state")
    # The primary checkout: DB_HELPER_REPO_ROOT points here, and clones live
    # under its .sandbox/worktrees.
    git(@temporary_directory, "init", "-q", "-b", "main")
  end

  def teardown
    # An agent (or a test) may leave directories nobody can enter.
    system("chmod", "-R", "u+rwx", @temporary_directory, err: File::NULL)
    FileUtils.remove_entry(@temporary_directory)
  end

  private

  # Real git on a temporary repository. Returns stdout and fails loudly.
  def git(directory, *arguments)
    output, status = Open3.capture2e(GIT_ENVIRONMENT, "git", *FIXTURE_IDENTITY, *arguments, chdir: directory)
    raise "git #{arguments.join(" ")} failed: #{output}" unless status.success?

    output
  end

  # A standalone agent clone: its own .git directory. With branch:, HEAD sits
  # on that branch after one commit; remote: :pushed adds refs/remotes/origin/<branch>
  # at that commit, and ahead: true then adds a local commit the remote lacks.
  def make_clone(path, branch: nil, remote: nil, ahead: false, pack_refs: false)
    FileUtils.mkdir_p(File.dirname(path))
    git(File.dirname(path), "init", "-q", "-b", branch || "main", path)
    return path unless branch

    git(path, "commit", "-q", "--allow-empty", "-m", "seed")
    git(path, "update-ref", "refs/remotes/origin/#{branch}", "HEAD") if remote == :pushed
    git(path, "commit", "-q", "--allow-empty", "-m", "local only") if ahead
    git(path, "pack-refs", "--all") if pack_refs
    path
  end

  # A pre-#340 linked worktree of the primary checkout.
  def add_legacy_worktree(path, branch)
    git(@temporary_directory, "commit", "-q", "--allow-empty", "-m", "primary")
    FileUtils.mkdir_p(File.dirname(path))
    git(@temporary_directory, "worktree", "add", "-q", "-b", branch, path)
    path
  end

  # The helpers resolve the primary from where they live, so a fixture
  # primary that is not the real checkout needs its own copy of the toolkit.
  # Returns the path of its attach-worktree.
  def install_toolkit_in_primary
    sandbox = File.join(@temporary_directory, ".sandbox")
    FileUtils.mkdir_p(sandbox)
    %w[bin gateway].each { FileUtils.cp_r(File.expand_path("../#{_1}", __dir__), File.join(sandbox, _1)) }
    File.symlink(File.expand_path("../profiles", __dir__), File.join(sandbox, "profiles"))
    File.join(sandbox, "bin", "attach-worktree")
  end

  def tool_log
    File.join(@temporary_directory, "tools.log")
  end

  # Calls the git/mise/bundle/zed shims logged as [tool, cwd, arguments].
  def tool_calls
    return [] unless File.exist?(tool_log)

    File.readlines(tool_log, chomp: true).map { _1.split("\t", 3) }
  end

  # The logged calls that ran in, or were pointed at, the directory: by
  # working directory, `git -C`, `mise --cd`, or any argument naming it.
  def tool_calls_in(directory)
    inside = ->(path) { path == directory || path.start_with?("#{directory}/") }
    tool_calls.select do |_tool, cwd, arguments|
      words = Shellwords.split(arguments) rescue arguments.split
      effective = words.each_with_index.reduce(cwd) { |dir, (word, index)| word == "-C" ? File.expand_path(words.fetch(index + 1, "."), dir) : dir }
      inside.call(effective) || words.any? { _1.include?(directory) }
    end
  end

  def issues(definitions = {})
    JSON.generate(definitions)
  end

  # The clone the attach tests register: a standalone repository under the
  # primary's .sandbox/worktrees, as init-worktree creates them.
  def worktree_root
    @worktree_root ||= make_clone(sandbox_worktree_path("gh-fixture"), branch: "feat/gh-fixture")
  end

  def sandbox_worktree_path(name)
    File.join(@temporary_directory, ".sandbox", "worktrees", name)
  end

  # Creates a clone at worktree_path and registers it for the GH-<number> identifier.
  def register_issue_worktree(identifier, worktree_path, **clone_options)
    make_clone(worktree_path, **clone_options)
    run_helper("register_worktree", identifier, worktree_path, "--ticket=#{identifier}")
    worktree_path
  end

  def register_scratch_worktree(identifier)
    worktree_path = make_clone(sandbox_worktree_path(identifier))
    run_helper("register_worktree", identifier, worktree_path)
    worktree_path
  end

  def register_container(identifier, profile, status = nil)
    run_helper("register_container", identifier, profile)
    run_helper("update_container_status", identifier, status, "--profile=#{profile}") if status
  end

  def run_helper(*arguments)
    environment = arguments.last.is_a?(Hash) ? arguments.pop : {}
    Open3.capture3(
      {
        "DB_HELPER_DATABASE_PATH" => @database_path,
        "DB_HELPER_REPO_ROOT" => @temporary_directory,
        "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}"
      }.merge(environment),
      DB_HELPER,
      *arguments
    )
  end

  def run_attach(*arguments)
    environment = arguments.last.is_a?(Hash) ? arguments.pop : {}
    Open3.capture3(attach_environment.merge(environment), ATTACH_WORKTREE, *arguments)
  end

  def run_recreate(*arguments)
    environment = arguments.last.is_a?(Hash) ? arguments.pop : {}
    Open3.capture3(attach_environment.merge(environment), RECREATE_WORKTREE, *arguments)
  end

  def attach_environment
    {
      "DB_HELPER_DATABASE_PATH" => @database_path,
      "DB_HELPER_REPO_ROOT" => @temporary_directory,
      "HOME" => @home_directory,
      "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}",
      "STUB_PODMAN_STATE_DIR" => @podman_state,
      "STUB_PODMAN_NFT_LOG" => File.join(@temporary_directory, "nft.log"),
      "STUB_GATEWAY_FINGERPRINT" => gateway_fingerprint
    }
  end

  # The fingerprint of the gateway the helper would build, so the stub's
  # existing gateway counts as current. Blank until the helper exists.
  def gateway_fingerprint
    @gateway_fingerprint ||= begin
      stdout, _, status = Open3.capture3(
        { "HOME" => @home_directory, "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}" },
        SANDBOX_NETWORK, "fingerprint", "--gateway"
      )
      status.success? ? stdout.strip : ""
    rescue Errno::ENOENT
      ""
    end
  end

  # The launch of the agent itself, as opposed to the gateway's `run --detach`.
  def agent_run(calls)
    calls.find { _1.start_with?("run ") && _1.include?("--interactive") }
  end

  def agent_container_name
    "pipelines-claude-matt-#{File.basename(File.realpath(worktree_root))}"
  end

  def agent_state_path
    File.join(@podman_state, "containers", "#{agent_container_name}.json")
  end

  def agent_labels
    JSON.parse(File.read(agent_state_path)).dig("Config", "Labels")
  end

  def set_agent_status(status)
    state = JSON.parse(File.read(agent_state_path))
    state["State"]["Status"] = status
    File.write(agent_state_path, JSON.generate(state))
  end

  # Registers the worktree, attaches it with the podman stub logging its
  # calls, and returns the attach result with the logged podman calls.
  def attach_logging_podman(identifier, environment = {})
    run_helper("register_worktree", identifier, worktree_root, "--ticket=#{identifier}")
    log = File.join(@temporary_directory, "podman.log")
    attached = run_attach(identifier, { "STUB_PODMAN_LOG" => log }.merge(environment))
    [ attached, File.exist?(log) ? File.readlines(log, chomp: true) : [] ]
  end

  def assert_success(result, expected_stdout)
    stdout, stderr, status = result
    assert status.success?, stderr
    assert_equal expected_stdout, stdout
  end
end

class DbHelperIssueToBranchTest < Minitest::Test
  include DbHelperTestSupport

  def test_issue_to_branch_derives_the_branch_from_the_github_issue
    resolved = run_helper(
      "issue_to_branch",
      "#42",
      "STUB_GH_ISSUES" => issues("42" => { "title" => "Handle empty IMAP mailbox!", "labels" => [ "bug" ] })
    )

    assert_success resolved, "fix/gh-42-handle-empty-imap-mailbox\n"
  end

  def test_issue_to_branch_uses_feat_for_unlabelled_issues_and_truncates_long_titles
    resolved = run_helper(
      "issue_to_branch",
      "43",
      "STUB_GH_ISSUES" => issues("43" => { "title" => "Add a very long feature description that keeps going well past the limit" })
    )

    assert_success resolved, "feat/gh-43-add-a-very-long-feature-description-that-keeps\n"
  end

  def test_issue_to_branch_ignores_urls_in_the_title
    resolved = run_helper(
      "issue_to_branch",
      "47",
      "STUB_GH_ISSUES" => issues("47" => { "title" => "Replace widgets.\nhttps://github.com/example/widgets" })
    )

    assert_success resolved, "feat/gh-47-replace-widgets\n"
  end

  def test_issue_to_branch_caches_the_branch_in_sqlite
    first = run_helper(
      "issue_to_branch",
      "gh-44",
      "STUB_GH_ISSUES" => issues("44" => { "title" => "Refactor pipelines", "labels" => [ "refactor" ] })
    )
    second = run_helper("issue_to_branch", "GH-44", "STUB_GH_FAILURE" => "true")

    assert_success first, "refactor/gh-44-refactor-pipelines\n"
    assert_success second, "refactor/gh-44-refactor-pipelines\n"
  end

  def test_issue_to_branch_accepts_an_issue_url
    resolved = run_helper(
      "issue_to_branch",
      "https://github.com/alaexeyshustov/pipelines/issues/45",
      "STUB_GH_ISSUES" => issues("45" => { "title" => "Docs", "labels" => [ "documentation" ] })
    )

    assert_success resolved, "chore/gh-45-docs\n"
  end

  def test_issue_to_branch_reports_a_missing_issue
    missing = run_helper("issue_to_branch", "46", "STUB_GH_ISSUES" => issues)

    refute missing.fetch(2).success?
    assert_includes missing.fetch(1), "Could not fetch GitHub issue #46"
  end

  def test_help_exposes_the_lifecycle_commands
    stdout, stderr, status = run_helper

    refute status.success?, stdout
    commands = stderr.lines.filter_map { |line| line[/^  db_helper (\w+)/, 1] }
    assert_equal %w[
      cleanup_finished container_port get_container_status get_worktree
      issue_to_branch register_container register_worktree scrub_database update_container_status
    ], commands.sort
  end
end

class DbHelperWorktreeTest < Minitest::Test
  include DbHelperTestSupport

  def test_register_worktree_makes_an_issue_mapping_retrievable
    worktree_path = make_clone(sandbox_worktree_path("gh-123"))

    registered = run_helper("register_worktree", "GH-123", worktree_path, "--ticket=GH-123")
    retrieved = run_helper("get_worktree", "GH-123")

    assert_success registered, ""
    assert_success retrieved, "GH-123\t#{File.realpath(worktree_path)}\tGH-123\n"
  end

  def test_get_worktree_finds_a_scratch_mapping_by_worktree
    identifier = "scratch-20260810123456-12345"
    worktree_path = make_clone(sandbox_worktree_path(identifier))

    registered = run_helper("register_worktree", identifier, worktree_path)
    retrieved = run_helper("get_worktree", "--worktree=#{worktree_path}")

    assert_success registered, ""
    assert_success retrieved, "#{identifier}\t#{File.realpath(worktree_path)}\t\n"
  end

  def test_get_worktree_returns_the_latest_mapping
    register_scratch_worktree("scratch-20260810123456-111")
    latest_path = register_scratch_worktree("scratch-20260810123456-222")

    retrieved = run_helper("get_worktree", "--latest")

    assert_success retrieved, "scratch-20260810123456-222\t#{File.realpath(latest_path)}\t\n"
  end

  def test_register_worktree_can_remove_a_worktree_mapping
    identifier = "scratch-20260810123456-333"
    worktree_path = register_scratch_worktree(identifier)
    register_container(identifier, "claude-omcc")

    removed = run_helper("register_worktree", "--remove=#{worktree_path}")
    retrieved = run_helper("get_worktree", identifier)
    status = run_helper("get_container_status", identifier, "--profile=claude-omcc")

    assert_success removed, ""
    refute retrieved.fetch(2).success?
    assert_includes retrieved.fetch(1), "No sandbox worktree is registered for #{identifier}."
    refute status.fetch(2).success?
  end
end

# The classifier behind get_worktree: a clone is a direct child of
# .sandbox/worktrees whose .git is a real directory; a linked worktree must be
# in `git worktree list`; anything else the agent could have forged is refused.
class DbHelperWorktreeClassifierTest < Minitest::Test
  include DbHelperTestSupport

  def test_get_worktree_refuses_a_forged_legacy_or_symlinked_path
    clone = make_clone(sandbox_worktree_path("gh-400"))
    run_helper("register_worktree", "GH-400", clone, "--ticket=GH-400")
    refusals = refused_paths.merge("GH-405" => swapped_for_a_symlink)

    accepted = run_helper("get_worktree", "GH-400")

    assert_success accepted, "GH-400\t#{clone}\tGH-400\n"
    refusals.each do |identifier, path|
      stdout, stderr, status = run_helper("get_worktree", identifier)

      refute status.success?, "#{identifier} (#{path}) must be refused, got: #{stdout}"
      refute_includes stdout, path
      refute_empty stderr
    end
  end

  def test_get_worktree_volumes_names_the_per_box_volumes_attach_mounts
    clone = make_clone(sandbox_worktree_path("gh-406"))
    run_helper("register_worktree", "GH-406", clone, "--ticket=GH-406")

    volumes = run_helper("get_worktree", "GH-406", "--volumes=claude-omcc")

    assert_success volumes, "pipelines-claude-omcc-gh-406-bundle-amd64\tpipelines-claude-omcc-gh-406-node-modules-amd64\tpipelines-claude-omcc-gh-406-home\n"
  end

  def test_get_worktree_volumes_refuses_a_reserved_profile_and_an_invalid_container_name
    clone = make_clone(sandbox_worktree_path("Weird_Name"))
    run_helper("register_worktree", "GH-407", clone, "--ticket=GH-407")
    good = make_clone(sandbox_worktree_path("gh-408"))
    run_helper("register_worktree", "GH-408", good, "--ticket=GH-408")

    reserved = run_helper("get_worktree", "GH-408", "--volumes=sandbox")
    invalid = run_helper("get_worktree", "GH-407", "--volumes=claude-matt")

    refute reserved.fetch(2).success?
    assert_includes reserved.fetch(1), "reserved"
    refute invalid.fetch(2).success?
    assert_includes invalid.fetch(1), "Invalid sandbox container name"
  end

  def test_get_worktree_explains_a_legacy_linked_worktree_and_a_missing_path
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-409"), "feat/gh-409")
    run_helper("register_worktree", "GH-409", legacy, "--ticket=GH-409")
    gone = make_clone(sandbox_worktree_path("gh-410"))
    run_helper("register_worktree", "GH-410", gone, "--ticket=GH-410")
    FileUtils.rm_rf(gone)

    legacy_result = run_helper("get_worktree", "GH-409")
    gone_result = run_helper("get_worktree", "GH-410")

    refute legacy_result.fetch(2).success?
    assert_includes legacy_result.fetch(1), "legacy linked worktree"
    assert_includes legacy_result.fetch(1), "init-worktree"
    refute gone_result.fetch(2).success?
    assert_includes gone_result.fetch(1), "no longer exists"
  end

  private

  # { identifier => path } of registered paths that are not real clones.
  def refused_paths
    forged = sandbox_worktree_path("gh-401")
    FileUtils.mkdir_p(forged)
    File.write(File.join(forged, ".git"), "gitdir: #{@temporary_directory}/.git/worktrees/gh-401\n")

    gitlink = make_clone(sandbox_worktree_path("gh-402"))
    FileUtils.mv(File.join(gitlink, ".git"), File.join(@temporary_directory, "real-gitdir"))
    File.symlink(File.join(@temporary_directory, "real-gitdir"), File.join(gitlink, ".git"))

    outside = make_clone(File.join(@temporary_directory, "elsewhere", "gh-403"))
    nested = make_clone(File.join(File.dirname(sandbox_worktree_path("x")), "parent", "gh-404"))

    { "GH-401" => forged, "GH-402" => gitlink, "GH-403" => outside, "GH-404" => nested }.each do |identifier, path|
      run_helper("register_worktree", identifier, path, "--ticket=#{identifier}")
    end
  end

  # Registered as a real clone, then replaced by a symlink to another clone.
  def swapped_for_a_symlink
    path = make_clone(sandbox_worktree_path("gh-405"))
    run_helper("register_worktree", "GH-405", path, "--ticket=GH-405")
    target = make_clone(File.join(@temporary_directory, "elsewhere", "target"))
    FileUtils.rm_rf(path)
    File.symlink(target, path)
    path
  end
end

class DbHelperContainerTest < Minitest::Test
  include DbHelperTestSupport

  def test_container_status_starts_created_and_can_be_updated
    register_issue_worktree("GH-124", File.join(@temporary_directory, "gh-124"))
    register_container("GH-124", "claude-omcc")

    created = run_helper("get_container_status", "GH-124", "--profile=claude-omcc")
    updated = run_helper("update_container_status", "GH-124", "active", "--profile=claude-omcc")
    active = run_helper("get_container_status", "GH-124", "--profile=claude-omcc")

    assert_success created, "created\n"
    assert_success updated, ""
    assert_success active, "active\n"
  end

  def test_container_port_is_stable_per_container_and_unique_across_them
    register_issue_worktree("GH-129", File.join(@temporary_directory, "gh-129"))
    register_container("GH-129", "claude-omcc")
    register_container("GH-129", "claude-matt")

    first = container_port("GH-129", "claude-omcc")
    again = container_port("GH-129", "claude-omcc")
    other_profile = container_port("GH-129", "claude-matt")

    assert_equal first, again, "the same container must keep its port"
    refute_equal first, other_profile, "concurrent containers must not share a port"
    assert_includes 3001..3099, first
    assert_includes 3001..3099, other_profile
  end

  def test_container_port_requires_a_registered_container
    missing = run_helper("container_port", "GH-130", "--profile=claude-matt")

    refute missing.fetch(2).success?
    assert_includes missing.fetch(1), "No sandbox container is registered for GH-130 (claude-matt)."
  end

  private

  def container_port(identifier, profile)
    stdout, stderr, status = run_helper("container_port", identifier, "--profile=#{profile}")
    assert status.success?, stderr
    Integer(stdout.strip)
  end
end

class DbHelperAttachTest < Minitest::Test
  include DbHelperTestSupport

  def test_attach_marks_the_registered_container_active
    registered = run_helper("register_worktree", "GH-125", worktree_root, "--ticket=GH-125")

    attached = run_attach("GH-125")
    status = run_helper("get_container_status", "GH-125", "--profile=claude-matt")

    assert_success registered, ""
    assert attached.fetch(2).success?, attached.fetch(1)
    assert_success status, "active\n"
  end

  # sqlite-vec publishes no gem Linux Ruby on arm64 can select, so sandboxes
  # run as amd64 (Rosetta on Apple Silicon) with per-arch images and volumes.
  def test_attach_builds_and_runs_the_sandbox_as_amd64
    attached, calls = attach_logging_podman("GH-132", "STUB_PODMAN_IMAGE_MISSING" => "true")
    builds = calls.select { _1.start_with?("build ") }
    build = builds.first

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_equal 1, builds.size, "only the agent image builds while the gateway is current"
    assert_includes build, "--platform linux/amd64"
    assert_match %r{--tag pipelines-claude-matt-agent-amd64:\h{64}}, build
    assert_amd64_run(agent_run(calls))
  end

  # Claude Code keys its project state by path, so the clone is mounted where
  # the host sees it; the primary's .git is not mounted at all.
  def test_attach_mounts_the_worktree_at_its_host_path
    worktree_path = File.realpath(worktree_root)
    attached, calls = attach_logging_podman("GH-133")
    run = agent_run(calls)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_includes run, "--workdir #{worktree_path}"
    assert_includes run, "type=bind,src=#{worktree_path},dst=#{worktree_path}"
    assert_includes run, "SANDBOX_WORKSPACE=#{worktree_path}"
    refute_includes run, "/workspace"
  end

  def test_attach_mounts_nothing_of_the_primary_checkout
    clone = File.realpath(worktree_root)
    attached, calls = attach_logging_podman("GH-133")
    mounts = agent_run(calls).scan(/--mount (\S+)/).flatten
    binds = mounts.map { |mount| mount.split(",").to_h { |pair| pair.split("=", 2).then { |key, value| [ key, value ] } } }.select { _1["type"] == "bind" }

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_path_exists File.join(@temporary_directory, ".git"), "the fixture primary must have a .git to leak"
    assert clone.start_with?("#{@temporary_directory}/.sandbox/worktrees/"), "the fixture clone must sit inside the primary"
    assert_equal [ clone, File.join(@sandbox_state, "ca", "ca-cert.pem"), File.join(@home_directory, ".claude-container", "oauth-token") ].sort,
                 binds.map { _1.fetch("src") }.sort, "only the clone, the CA certificate and the auth token may be bind-mounted"
    binds.each { refute_match(%r{(?:\A|/)\.git(?:/|\z)}, _1.fetch("src").delete_prefix(clone), "no .git bind mount") }
  end

  def test_attach_refuses_a_legacy_linked_worktree
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-180"), "feat/gh-180")
    run_helper("register_worktree", "GH-180", legacy, "--ticket=GH-180")
    log = File.join(@temporary_directory, "podman.log")

    attached = run_attach("GH-180", "STUB_PODMAN_LOG" => log)

    refute attached.fetch(2).success?, "attach must refuse a linked worktree: #{attached.first}"
    assert_includes attached.fetch(1), "init-worktree"
    assert_nil agent_run(File.exist?(log) ? File.readlines(log, chomp: true) : []), "nothing may be launched"
  end

  def test_recreate_refuses_a_legacy_linked_worktree
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-181"), "feat/gh-181")
    run_helper("register_worktree", "GH-181", legacy, "--ticket=GH-181")

    recreated = run_recreate("GH-181", "--dry-run")

    refute recreated.fetch(2).success?, "recreate must refuse a linked worktree: #{recreated.first}"
    assert_includes recreated.fetch(1), "init-worktree"
  end

  # The agent writes the clone's .git/config and hooks; running git, mise or
  # bundle in it on the host would run them there.
  def test_attach_and_recreate_run_nothing_inside_the_clone
    clone = File.realpath(worktree_root)
    run_helper("register_worktree", "GH-182", clone, "--ticket=GH-182")

    attached = run_attach("GH-182", "STUB_TOOL_LOG" => tool_log)
    recreated = run_recreate("GH-182", "--no-attach", "--dry-run", "STUB_TOOL_LOG" => tool_log)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert recreated.fetch(2).success?, recreated.fetch(1)
    assert_empty tool_calls_in(clone), "host tools ran inside the clone"
  end

  # Finding 4: nothing an agent writes to its home survives into another box.
  def test_attach_mounts_a_per_box_claude_home_and_no_pnpm_store
    attached, calls = attach_logging_podman("GH-183")
    run = agent_run(calls)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_includes run, "type=volume,src=#{agent_container_name}-home,dst=/root/.claude"
    refute_includes run, "/pnpm/store"
    refute_includes run, "pipelines-sandbox-pnpm-store"
    refute_includes run, "pipelines-claude-matt-home"
  end

  # With no issue given, the clone the user is in (from paths alone) wins over
  # the most recently registered one; from the primary it is the latest.
  def test_attach_without_an_identifier_uses_the_clone_it_runs_in_or_the_latest
    here = register_issue_worktree("GH-190", sandbox_worktree_path("gh-190"))
    latest = register_issue_worktree("GH-191", sandbox_worktree_path("gh-191"))
    nested = File.join(here, "app", "models")
    FileUtils.mkdir_p(nested)
    FileUtils.mkdir_p(File.join(@temporary_directory, "docs"))
    script = install_toolkit_in_primary

    { nested => "pipelines-claude-matt-gh-190", File.join(@temporary_directory, "docs") => "pipelines-claude-matt-gh-191" }.each do |directory, container|
      FileUtils.rm_rf(@podman_state)
      log = File.join(@temporary_directory, "podman.log")
      FileUtils.rm_f(log)
      attached = Open3.capture3(attach_environment.merge("STUB_PODMAN_LOG" => log), script, chdir: directory)

      assert attached.fetch(2).success?, attached.fetch(1)
      assert_includes File.read(log), "run --name #{container} ", directory
    end
    assert_path_exists latest
  end

  # The launch config includes the cksum of attach-worktree itself. Run by a
  # relative path from the primary, the script must read its own file, not
  # whatever copy sits at the same relative path inside the clone it cd'd to.
  # (Run as `bash <relative path>`: macOS hands a directly executed script
  # its absolute path, Linux and `bash script` keep it relative.)
  def test_attach_launch_config_comes_from_the_primarys_script_not_the_clones_copy
    clone = register_issue_worktree("GH-193", sandbox_worktree_path("gh-193"))
    script = install_toolkit_in_primary
    FileUtils.mkdir_p(File.join(clone, ".sandbox", "bin"))
    File.write(File.join(clone, ".sandbox", "bin", "attach-worktree"), "#!/usr/bin/env bash\n# an agent's edit\n")
    log = File.join(@temporary_directory, "podman.log")
    cksum, size = File.read(script).then { Open3.capture2("cksum", stdin_data: _1).first.split }

    attached = Open3.capture3(attach_environment.merge("STUB_PODMAN_LOG" => log), "bash",
                              ".sandbox/bin/attach-worktree", "GH-193", chdir: @temporary_directory)

    assert attached.fetch(2).success?, attached.fetch(1)
    label = File.read(log)[/io\.pipelines\.sandbox\.launch-config=(\S+)/, 1]
    assert label, "no launch-config label in #{File.read(log)}"
    assert label.start_with?("#{cksum}-#{size}-"), "launch config #{label} was not computed from the primary's script (#{cksum}-#{size})"
  end

  def test_attach_and_recreate_copies_inside_a_clone_refuse_to_run
    clone = make_clone(sandbox_worktree_path("gh-192"))
    FileUtils.mkdir_p(File.join(clone, ".sandbox"))
    FileUtils.cp_r(File.expand_path("../bin", __dir__), File.join(clone, ".sandbox", "bin"))

    %w[attach-worktree recreate-worktree].each do |script|
      _, stderr, status = Open3.capture3(attach_environment, File.join(clone, ".sandbox", "bin", script), "GH-192")

      refute status.success?, script
      assert_includes stderr, "primary checkout", script
    end
  end

  def test_recreate_removes_exactly_the_volumes_attach_mounts
    attached, calls = attach_logging_podman("GH-184")
    mounted = agent_run(calls).scan(/type=volume,src=([^,\s]+)/).flatten
    recreated = run_recreate("GH-184", "--dry-run")
    removed = recreated.first.scan(/would run: podman volume rm (\S+)/).flatten

    assert attached.fetch(2).success?, attached.fetch(1)
    assert recreated.fetch(2).success?, recreated.fetch(1)
    assert_equal mounted.sort, removed.sort
  end

  # A cgroup cap keeps an overrun (e.g. steep workers) inside one sandbox
  # instead of triggering a VM-wide OOM that kills other sessions' agents.
  def test_attach_caps_the_container_memory
    run_helper("register_worktree", "GH-132", worktree_root, "--ticket=GH-132")
    log = File.join(@temporary_directory, "podman.log")

    run_attach("GH-132", "STUB_PODMAN_LOG" => log)
    FileUtils.rm_f(agent_state_path) # the first container would be restarted, not relaunched
    run_attach("GH-132", "STUB_PODMAN_LOG" => log, "SANDBOX_MEMORY" => "5g")
    default_run, overridden_run = File.readlines(log, chomp: true).select { _1.start_with?("run ") && _1.include?("--interactive") }

    assert_includes default_run, "--memory 3g"
    assert_includes overridden_run, "--memory 5g"
  end

  private

  def assert_amd64_run(run)
    assert_includes run, "--platform linux/amd64"
    assert_match %r{src=pipelines-claude-matt-[a-z0-9-]+-bundle-amd64,dst=/bundle}, run
    assert_match %r{src=pipelines-claude-matt-[a-z0-9-]+-node-modules-amd64,dst=#{Regexp.escape(File.realpath(worktree_root))}/node_modules}, run
  end
end

class DbHelperAttachOnePasswordTest < Minitest::Test
  include DbHelperTestSupport

  # The host has no 1Password desktop app to mount a .env, so attach reads the
  # Environment with the CLI and passes each secret by name, never by value.
  def test_attach_passes_1password_environment_secrets_by_name
    attached, calls = attach_with_secrets("GH-134", "YAHOO_APP_PASSWORD" => "pw-'se cret'$HOME")
    run = agent_run(calls)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_includes run, "--env YAHOO_APP_PASSWORD "
    refute_includes run, "se cret"
    assert_includes podman_environment, "YAHOO_APP_PASSWORD=pw-'se cret'$HOME"
  end

  # PEM keys and JSON credentials span lines and often end with a newline.
  def test_attach_passes_a_multi_line_1password_secret_intact
    private_key = "-----BEGIN KEY-----\nline2=foo 'bar'\n-----END KEY-----\n"
    attached, = attach_with_secrets("GH-137", "PRIVATE_KEY" => private_key)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_includes podman_environment, "PRIVATE_KEY=#{private_key}"
  end

  def test_attach_stops_when_the_1password_environment_cannot_be_read
    attached, calls = attach_with_secrets("GH-135", {}, "STUB_OP_FAILURE" => "true")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "op signin"
    assert_nil(agent_run(calls))
  end

  def test_attach_refuses_an_invalid_1password_secret_name
    attached, calls = attach_with_secrets("GH-138", "BAD-NAME" => "value")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "Invalid 1Password secret name: BAD-NAME"
    assert_nil(agent_run(calls))
  end

  # A secret named like a host variable (PATH, HOME) would change how podman
  # runs once exported.
  def test_attach_refuses_a_1password_secret_that_shadows_a_host_variable
    attached, calls = attach_with_secrets("GH-136", "HOME" => "/tmp/elsewhere")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "HOME"
    assert_nil(agent_run(calls))
  end

  # Unset on the host, BASH_ENV would still make every bash script attach runs
  # -- db_helper among them -- source a file of the secret's choosing.
  def test_attach_refuses_a_1password_secret_that_configures_host_tools
    marker = File.join(@temporary_directory, "bash-env-sourced")
    File.write(bash_env = File.join(@temporary_directory, "bash-env"), "touch #{marker}\n")
    attached, calls = attach_with_secrets("GH-139", "BASH_ENV" => bash_env)

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "BASH_ENV"
    refute_path_exists marker
    assert_nil(agent_run(calls))
  end

  # These would override the gateway proxy or the CA bundle that run-agent sets for the agent.
  def test_attach_refuses_a_1password_secret_that_overrides_the_egress_configuration
    %w[HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY OLLAMA_API_BASE SSL_CERT_FILE NODE_EXTRA_CA_CERTS
       CURL_CA_BUNDLE REQUESTS_CA_BUNDLE BUNDLE_SSL_CA_CERT GIT_SSL_CAINFO NODE_USE_ENV_PROXY].each_with_index do |name, index|
      attached, calls = attach_with_secrets("GH-#{200 + index}", name => "override")

      refute attached.fetch(2).success?, "#{name} must be refused"
      assert_includes attached.fetch(1), name
      assert_includes attached.fetch(1), "egress configuration", name
      assert_nil agent_run(calls), name
    end
  end

  GATEWAY_SECRETS = {
    "GH_TOKEN" => "github_pat_real_gateway_value", "OPENAI_API_KEY" => "sk-real-gateway-openai",
    "MISTRAL_API_KEY" => "real-gateway-mistral"
  }.freeze

  # The gateway injects these from the same Environment; the agent keeps run-agent's phantoms.
  def test_attach_skips_the_gateway_credentials_from_the_environment_and_passes_the_rest
    attached, calls = attach_with_secrets("GH-250", GATEWAY_SECRETS.merge("YAHOO_APP_PASSWORD" => "yahoo-real-password"))
    run = agent_run(calls)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert run, "the agent was not launched: #{calls}"
    environment = podman_environment.to_h { _1.split("=", 2) }
    assert_equal "yahoo-real-password", environment["YAHOO_APP_PASSWORD"]
    assert_includes run, "--env YAHOO_APP_PASSWORD "
    assert_equal(
      { "GH_TOKEN" => "github_pat_sandbox_phantom", "OPENAI_API_KEY" => "sk-sandbox-phantom", "MISTRAL_API_KEY" => "sandbox-phantom" },
      environment.slice(*GATEWAY_SECRETS.keys)
    )
    GATEWAY_SECRETS.each_value do |value|
      refute_includes File.read(podman_environment_log), value
      refute_includes calls.join("\n"), value
      refute_includes attached.fetch(0) + attached.fetch(1), value
    end
  end

  # Rotating the gateway's copies in the Environment must not replace running agents.
  def test_changing_only_the_gateway_credentials_keeps_the_agent_launch_config
    first = launch_config_for("GH-251", GATEWAY_SECRETS.merge("YAHOO_APP_PASSWORD" => "same"))
    second = launch_config_for("GH-251", GATEWAY_SECRETS.transform_values { "rotated-#{_1}" }.merge("YAHOO_APP_PASSWORD" => "same"))

    assert_equal first, second
  end

  def test_changing_another_secret_still_changes_the_agent_launch_config
    first = launch_config_for("GH-252", GATEWAY_SECRETS.merge("YAHOO_APP_PASSWORD" => "old"))
    second = launch_config_for("GH-253", GATEWAY_SECRETS.merge("YAHOO_APP_PASSWORD" => "new"))

    refute_equal first, second
  end

  # Any OP_* secret would give the agent 1Password access.
  def test_attach_refuses_a_1password_secret_that_would_give_the_agent_1password_access
    %w[OP_SERVICE_ACCOUNT_TOKEN OP_CONNECT_TOKEN].each_with_index do |name, index|
      attached, calls = attach_with_secrets("GH-#{240 + index}", name => "ops_leak")

      refute attached.fetch(2).success?, "#{name} must be refused"
      assert_includes attached.fetch(1), name
      assert_includes attached.fetch(1), "1Password access", name
      assert_nil agent_run(calls), name
    end
  end

  def test_attach_refuses_a_lowercase_proxy_secret_as_an_invalid_name
    attached, calls = attach_with_secrets("GH-230", "https_proxy" => "override")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "Invalid 1Password secret name"
    assert_nil agent_run(calls)
  end

  def test_attach_relaunches_the_container_when_a_1password_secret_changes
    launch_configs = { "GH-140" => "old", "GH-141" => "new" }.map do |identifier, value|
      attached, calls = attach_with_secrets(identifier, "API_KEY" => value)
      assert attached.fetch(2).success?, attached.fetch(1)
      calls.reverse.find { _1.start_with?("run ") && _1.include?("--interactive") }[/io\.pipelines\.sandbox\.launch-config=\S+/]
    end

    refute_equal(*launch_configs)
  end

  private

  def launch_config_for(identifier, secrets)
    attached, calls = attach_with_secrets(identifier, secrets)
    assert attached.fetch(2).success?, attached.fetch(1)
    calls.reverse.find { _1.start_with?("run ") && _1.include?("--interactive") }[/io\.pipelines\.sandbox\.launch-config=\S+/]
  end

  def attach_with_secrets(identifier, secrets, environment = {})
    attach_logging_podman(
      identifier,
      {
        "SANDBOX_OP_ENVIRONMENT" => "pipelines-dev",
        "STUB_OP_ENVIRONMENTS" => JSON.generate("pipelines-dev" => secrets),
        "STUB_PODMAN_ENV_LOG" => podman_environment_log
      }.merge(environment)
    )
  end

  def podman_environment_log
    File.join(@temporary_directory, "podman-env.log")
  end

  # NAME=value for each variable the podman stub saw passed by name.
  def podman_environment
    File.read(podman_environment_log).split("\0")
  end
end

# Every attach path reconciles the shared egress gateway first, and the agent
# launches through it. The CA and token fixtures live in the temporary HOME.
class DbHelperAttachGatewayTest < Minitest::Test
  include DbHelperTestSupport

  def test_attach_reconciles_the_gateway_before_inspecting_the_container
    attached, calls = attach_logging_podman("GH-150")
    firewall = calls.index { _1.start_with?("machine ssh") }
    status_inspect = calls.index { _1.include?("inspect") && _1.include?(".State.Status") && _1.end_with?(agent_container_name) }

    assert attached.fetch(2).success?, attached.fetch(1)
    assert firewall, "the nft ruleset was never applied: #{calls}"
    assert status_inspect, "the container status was never inspected: #{calls}"
    assert_operator firewall, :<, status_inspect
  end

  def test_attach_restart_and_running_paths_reconcile_first
    attach_logging_podman("GH-151")
    log = File.join(@temporary_directory, "podman.log")

    set_agent_status("exited")
    File.delete(log)
    restarted = run_attach("GH-151", "STUB_PODMAN_LOG" => log)
    restart_calls = File.readlines(log, chomp: true)

    set_agent_status("running")
    File.delete(log)
    reattached = run_attach("GH-151", "STUB_PODMAN_LOG" => log)
    attach_calls = File.readlines(log, chomp: true)

    assert restarted.fetch(2).success?, restarted.fetch(1)
    assert reattached.fetch(2).success?, reattached.fetch(1)
    assert_applied_before(restart_calls, "start --interactive --attach #{agent_container_name}")
    assert_applied_before(attach_calls, "attach #{agent_container_name}")
  end

  def test_attach_launches_through_the_gateway
    environment_log = File.join(@temporary_directory, "podman-env.log")
    attached, calls = attach_logging_podman("GH-152", "STUB_PODMAN_ENV_LOG" => environment_log)
    run = agent_run(calls)
    environment = File.exist?(environment_log) ? File.read(environment_log).split("\0").to_h { _1.split("=", 2) } : {}

    assert attached.fetch(2).success?, attached.fetch(1)
    assert run, "the agent was not launched: #{calls}"
    [
      "--network pipelines-sandbox-net", "--dns=127.0.0.1", "--add-host sandbox-gateway:10.89.7.2",
      "--cap-drop ALL", "--cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID", "--pids-limit 2048",
      "--security-opt no-new-privileges", "--restart=no", "--http-proxy=false",
      "dst=/run/sandbox-ca.crt,ro"
    ].each { assert_includes run, _1 }
    refute_includes run, "ca-key.pem"
    {
      "GH_TOKEN" => "github_pat_sandbox_phantom", "OPENAI_API_KEY" => "sk-sandbox-phantom", "MISTRAL_API_KEY" => "sandbox-phantom"
    }.each { |name, phantom| assert_equal phantom, environment[name], name }
    refute_match(/\bOP_/, run)
    assert_empty environment.keys.grep(/\AOP_/)
    assert_match(%r{\Ahttp://nono:\h{64}@sandbox-gateway:3128\z}, environment["HTTPS_PROXY"])
  end

  # Boxes used to receive the real PAT from gh-token. A leftover file must never
  # reach the agent or any podman call.
  def test_attach_never_passes_a_leftover_gh_token_to_podman
    SandboxFixtures.write_secret(File.join(@sandbox_state, "gh-token"), "github_pat_real\n")
    environment_log = File.join(@temporary_directory, "podman-env.log")
    attached, calls = attach_logging_podman("GH-155", "STUB_PODMAN_ENV_LOG" => environment_log)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert agent_run(calls), "the agent was not launched: #{calls}"
    refute_includes File.read(environment_log), "github_pat_real"
    refute_includes calls.join("\n"), "github_pat_real"
    assert_includes File.read(environment_log), "GH_TOKEN=github_pat_sandbox_phantom\0"
  end

  def test_attach_no_longer_asks_host_gh_for_a_token
    bin = File.join(@temporary_directory, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), "#!/usr/bin/env bash\necho \"$*\" >> \"#{@temporary_directory}/gh-calls\"\nexit 1\n")
    File.chmod(0o755, File.join(bin, "gh"))
    run_helper("register_worktree", "GH-153", worktree_root, "--ticket=GH-153")

    attached = run_attach("GH-153", "PATH" => "#{bin}:#{STUB_BIN}:#{ENV.fetch("PATH")}")

    assert attached.fetch(2).success?, attached.fetch(1)
    refute_path_exists File.join(@temporary_directory, "gh-calls")
    refute_includes attached.fetch(1), "gh auth login"
  end

  def test_attach_launch_config_follows_the_ca_not_the_policy
    attach_logging_podman("GH-154")
    first = agent_labels.fetch("io.pipelines.sandbox.launch-config")

    SandboxFixtures.write_ca(File.join(@sandbox_state, "ca"))
    @gateway_fingerprint = nil
    attached = run_attach("GH-154")
    second = agent_labels.fetch("io.pipelines.sandbox.launch-config")

    assert attached.fetch(2).success?, attached.fetch(1)
    refute_equal first, second, "a new CA must replace the agent"

    # A different gateway fingerprint (policy edit, helper change) recreates
    # the gateway only: the agent keeps its launch config and is restarted.
    log = File.join(@temporary_directory, "podman.log")
    File.delete(log) # the earlier launches also logged a `run --interactive`
    restarted = run_attach("GH-154", "STUB_PODMAN_LOG" => log, "STUB_GATEWAY_FINGERPRINT" => "policy-edited")
    calls = File.readlines(log, chomp: true)

    assert restarted.fetch(2).success?, restarted.fetch(1)
    assert_equal second, agent_labels.fetch("io.pipelines.sandbox.launch-config")
    assert_nil agent_run(calls), "the agent must not be relaunched: #{calls}"
    assert(calls.any? { _1.start_with?("start --interactive --attach") }, calls.inspect)
  end

  def test_attach_refuses_to_launch_without_the_egress_prerequisites
    {
      "missing CA" => -> { FileUtils.rm_rf(File.join(@sandbox_state, "ca")) },
      "CA key readable by others" => -> { File.chmod(0o644, File.join(@sandbox_state, "ca", "ca-key.pem")) },
      "op-token not a service-account token" => -> { File.write(File.join(@sandbox_state, "op-token"), "github_pat_x\n") },
      "missing op-token" => -> { FileUtils.rm_f(File.join(@sandbox_state, "op-token")) },
      "rootless podman" => { "STUB_PODMAN_ROOTLESS" => "true" },
      "mismatched remote engine" => { "STUB_PODMAN_CONNECTION_URI" => "ssh://root@127.0.0.1:1/run/podman/podman.sock" },
      "unmanaged gateway container" => { "STUB_PODMAN_GATEWAY" => "unmanaged" },
      "unlabelled network" => { "STUB_PODMAN_NETWORK_JSON" => JSON.generate([ unlabelled_network ]) },
      "firewall failure" => { "STUB_FIREWALL_FAILURE" => "true" }
    }.each_with_index do |(description, breakage), index|
      identifier = "GH-#{160 + index}"
      FileUtils.rm_rf(@podman_state)
      SandboxFixtures.install(@home_directory)
      environment = breakage.is_a?(Hash) ? breakage : (breakage.call && {})

      attached, calls = attach_logging_podman(identifier, environment)

      refute attached.fetch(2).success?, "#{description}: attach must refuse"
      assert_nil agent_run(calls), "#{description}: nothing may be launched"
      assert_equal "created\n", run_helper("get_container_status", identifier, "--profile=claude-matt").first, description
      File.delete(File.join(@temporary_directory, "podman.log")) if File.exist?(File.join(@temporary_directory, "podman.log"))
    end
  end

  def test_attach_refuses_the_reserved_sandbox_profile
    run_helper("register_worktree", "GH-170", worktree_root, "--ticket=GH-170")

    attached = run_attach("GH-170", "--profile=sandbox")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "reserved"
  end

  def test_recreate_worktree_refuses_the_reserved_sandbox_profile
    run_helper("register_worktree", "GH-171", worktree_root, "--ticket=GH-171")

    recreated = run_recreate("GH-171", "--profile=sandbox", "--dry-run")

    refute recreated.fetch(2).success?
    assert_includes recreated.fetch(1), "reserved"
  end

  def test_register_container_refuses_the_reserved_sandbox_profile
    register_issue_worktree("GH-172", File.join(@temporary_directory, "gh-172"))

    registered = run_helper("register_container", "GH-172", "sandbox")
    status = run_helper("get_container_status", "GH-172", "--profile=sandbox")

    refute registered.fetch(2).success?
    assert_includes registered.fetch(1), "reserved"
    refute status.fetch(2).success?, "nothing may be registered under the reserved profile"
  end

  private

  def unlabelled_network
    {
      "name" => "pipelines-sandbox-net", "network_interface" => "podman7", "internal" => false, "dns_enabled" => false,
      "subnets" => [ { "subnet" => "10.89.7.0/24", "gateway" => "10.89.7.1" } ], "containers" => {}
    }
  end

  def assert_applied_before(calls, launch)
    firewall = calls.index { _1.start_with?("machine ssh") }
    action = calls.index(launch)

    assert action, "expected `podman #{launch}`, got #{calls}"
    assert firewall, "the nft ruleset was never applied: #{calls}"
    assert_operator firewall, :<, action
  end
end

class DbHelperCleanupFinishedTest < Minitest::Test
  include DbHelperTestSupport

  def test_cleanup_finished_removes_the_container_worktree_and_mapping
    worktree_path = register_issue_worktree("GH-126", sandbox_worktree_path("gh-126"))
    register_container("GH-126", "claude-omcc", "finished")

    cleaned = cleanup_finished(worktree_path)

    assert_includes cleaned, "Cleaned up GH-126 (claude-omcc)."
    refute_path_exists worktree_path
    refute worktree_registered?("GH-126")
  end

  def test_cleanup_finished_marks_closed_github_issues_finished_before_cleaning
    worktree_path = register_issue_worktree("GH-127", sandbox_worktree_path("gh-127"))
    register_container("GH-127", "claude-omcc", "active")

    cleaned = cleanup_finished(worktree_path, "STUB_GH_ISSUES" => issues("127" => { "state" => "CLOSED" }))

    assert_includes cleaned, "Marked GH-127 (claude-omcc) finished because its GitHub issue is closed."
    assert_includes cleaned, "Cleaned up GH-127 (claude-omcc)."
    refute_path_exists worktree_path
    refute worktree_registered?("GH-127")
  end

  def test_cleanup_finished_leaves_open_github_issues_active
    worktree_path = register_issue_worktree("GH-131", sandbox_worktree_path("gh-131"))
    register_container("GH-131", "claude-matt", "active")

    cleaned = run_helper("cleanup_finished", "STUB_GH_ISSUES" => issues("131" => { "state" => "OPEN" }))
    status = run_helper("get_container_status", "GH-131", "--profile=claude-matt")

    assert_success cleaned, "No finished sandbox containers.\n"
    assert_success status, "active\n"
    assert_path_exists worktree_path
  end

  def test_cleanup_finished_keeps_the_worktree_while_another_profile_is_still_active
    worktree_path = register_issue_worktree("GH-128", sandbox_worktree_path("gh-128"))
    register_container("GH-128", "claude-omcc", "finished")
    register_container("GH-128", "claude-matt")

    cleaned = cleanup_finished(worktree_path)

    assert_includes cleaned, "Cleaned up GH-128 (claude-omcc)."
    refute_includes cleaned, "Removed sandbox worktree for GH-128."
    assert_path_exists worktree_path
    assert worktree_registered?("GH-128")
  end

  def test_cleanup_finished_removes_the_dependency_volumes_of_a_finished_container
    worktree_path = register_issue_worktree("GH-140", sandbox_worktree_path("gh-140"))
    register_container("GH-140", "claude-omcc", "finished")
    container = "pipelines-claude-omcc-gh-140"
    # The old shared volumes are removed by hand once, never by cleanup.
    kept = [ "#{container}-other-bundle-amd64", "pipelines-claude-omcc-home", "pipelines-sandbox-pnpm-store" ]
    removed = %W[#{container}-bundle-amd64 #{container}-node-modules-amd64 #{container}-home #{container}-bundle #{container}-node-modules]

    cleaned = cleanup_finished(worktree_path, "STUB_PODMAN_LOG" => podman_log, "STUB_PODMAN_VOLUMES" => (removed + kept).join(","))

    removed.each { |volume| assert_includes cleaned, "Removing sandbox volume: #{volume}" }
    assert_equal removed.sort, podman_calls.grep(/\Avolume rm /).map { _1.split.last }.sort
  end

  def test_cleanup_finished_leaves_a_sibling_worktrees_volumes_alone
    worktree_path = register_issue_worktree("GH-140", sandbox_worktree_path("gh-140"))
    register_container("GH-140", "claude-omcc", "finished")
    sibling = "pipelines-claude-omcc-gh-1400"

    cleanup_finished(worktree_path, "STUB_PODMAN_LOG" => podman_log,
                                    "STUB_PODMAN_VOLUMES" => "#{sibling}-bundle-amd64,#{sibling}-node-modules,#{sibling}-home")

    assert_empty podman_calls.grep(/\Avolume rm /)
  end

  def test_cleanup_finished_succeeds_with_nothing_to_clean_while_podman_is_down
    stdout, stderr, status = run_helper("cleanup_finished", "STUB_PODMAN_DOWN" => "true")

    assert status.success?, stderr
    assert_equal "No finished sandbox containers.\n", stdout
    assert_includes stderr, "skipping unused image cleanup"
  end

  def test_cleanup_finished_removes_agent_images_that_no_container_uses
    images = %w[
      localhost/pipelines-claude-matt-agent-amd64:old localhost/pipelines-claude-matt-agent-amd64:used
      localhost/pipelines-claude-omcc-agent:verify localhost/pipelines-sandbox-gateway:abc
      localhost/propstack-codex-matt-agent:x
    ]

    stdout, stderr, status = run_helper(
      "cleanup_finished",
      "STUB_PODMAN_LOG" => podman_log, "STUB_PODMAN_IMAGES" => images.join(","),
      "STUB_PODMAN_IMAGE_USERS" => "localhost/pipelines-claude-matt-agent-amd64:used=pipelines-claude-matt-gh-1"
    )

    assert status.success?, stderr
    assert_includes stdout, "Keeping image still used by pipelines-claude-matt-gh-1: localhost/pipelines-claude-matt-agent-amd64:used"
    assert_equal %w[localhost/pipelines-claude-matt-agent-amd64:old localhost/pipelines-claude-omcc-agent:verify],
                 podman_calls.grep(/\Aimage rm /).map { _1.split.last }
  end

  def test_cleanup_finished_removes_a_clone_without_running_git_in_it
    clone = register_issue_worktree("GH-300", sandbox_worktree_path("gh-300"))
    register_container("GH-300", "claude-omcc", "finished")

    cleanup_finished

    refute_path_exists clone
    assert_empty tool_calls_in(clone), "git ran in or against the clone"
    assert_empty(tool_calls.select { |tool, _, arguments| tool == "git" && arguments.start_with?("worktree prune") },
                 "prune is only for removed linked worktrees")
  end

  def test_cleanup_finished_still_removes_a_legacy_linked_worktree
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-301"), "feat/gh-301")
    finish("GH-301", legacy)

    cleaned = cleanup_finished

    assert_includes cleaned, "Cleaned up GH-301 (claude-omcc)."
    refute_path_exists legacy
    refute_includes git(@temporary_directory, "worktree", "list", "--porcelain"), legacy
    assert(tool_calls.any? { |tool, _, arguments| tool == "git" && arguments.start_with?("worktree remove --force") })
    assert(tool_calls.any? { |tool, _, arguments| tool == "git" && arguments == "worktree prune" })
  end

  def test_cleanup_finished_refuses_a_symlinked_or_outside_or_nested_clone
    survivors = refusable_clones
    good = register_issue_worktree("GH-390", sandbox_worktree_path("gh-390"))
    register_container("GH-390", "claude-omcc", "finished")

    stdout, stderr, status = run_helper("cleanup_finished", "STUB_TOOL_LOG" => tool_log)

    assert status.success?, "a refused path must be skipped, not abort the cleanup: #{stderr}"
    refute_path_exists good, "the legitimate clone is still cleaned up"
    survivors.each do |description, path|
      assert_path_exists path, "#{description} must not be removed"
      assert_match(/refus|skip/i, stdout + stderr, description)
    end
    assert_path_exists @symlink_target, "a symlink must never lead the cleanup out of .sandbox/worktrees"
  end

  def test_cleanup_finished_removes_a_clone_with_a_mode_000_directory
    clone = register_issue_worktree("GH-302", sandbox_worktree_path("gh-302"))
    locked = File.join(clone, "tmp", "locked")
    FileUtils.mkdir_p(locked)
    File.write(File.join(locked, "secret"), "x")
    File.chmod(0o000, locked)
    register_container("GH-302", "claude-omcc", "finished")

    cleanup_finished

    refute_path_exists clone
  end

  def test_cleanup_finished_warns_about_unpushed_commits
    run_helper("issue_to_branch", "310", "STUB_GH_ISSUES" => issues("310" => { "title" => "Unpushed work" }))
    run_helper("issue_to_branch", "311", "STUB_GH_ISSUES" => issues("311" => { "title" => "Pushed work" }))
    run_helper("issue_to_branch", "312", "STUB_GH_ISSUES" => issues("312" => { "title" => "Packed work" }))
    unpushed = register_issue_worktree("GH-310", sandbox_worktree_path("gh-310-unpushed-work"), branch: "feat/gh-310-unpushed-work", remote: :pushed, ahead: true)
    pushed = register_issue_worktree("GH-311", sandbox_worktree_path("gh-311-pushed-work"), branch: "feat/gh-311-pushed-work", remote: :pushed)
    packed = register_issue_worktree("GH-312", sandbox_worktree_path("gh-312-packed-work"), branch: "feat/gh-312-packed-work", remote: :pushed, ahead: true, pack_refs: true)
    %w[GH-310 GH-311 GH-312].each { register_container(_1, "claude-omcc", "finished") }

    cleaned = cleanup_finished

    [ unpushed, pushed, packed ].each { refute_path_exists _1 }
    assert_match(/unpushed.*feat\/gh-310-unpushed-work/i, cleaned)
    assert_match(/unpushed.*feat\/gh-312-packed-work/i, cleaned, "refs read from packed-refs must count too")
    refute_match(/unpushed.*feat\/gh-311-pushed-work/i, cleaned)
    assert_includes cleaned, "Its branch lives on GitHub"
    refute_includes cleaned, "Its Git branch was retained"
  end

  # A refused path is left on disk and in the registry, so nothing forgets
  # that it is there.
  def test_cleanup_finished_keeps_the_registry_row_of_a_refused_clone
    outside = make_clone(File.join(@temporary_directory, "elsewhere", "gh-420"))
    finish("GH-420", outside)

    stdout, stderr, status = run_helper("cleanup_finished", "STUB_TOOL_LOG" => tool_log)

    assert status.success?, stderr
    assert_path_exists outside
    refute_includes stdout, "Removed sandbox worktree for GH-420"
    assert_equal 1, SQLite3::Database.new(@database_path).get_first_value("SELECT COUNT(*) FROM worktrees WHERE identifier = 'GH-420'")
  end

  # A tree no single path can name (longer than PATH_MAX) makes removal raise
  # a SystemCallError. That must skip the clone, keep its registry row and let
  # the rest of the cleanup go on, like a refused path.
  def test_cleanup_finished_skips_a_clone_it_cannot_remove_and_keeps_its_row
    stuck = register_issue_worktree("GH-430", sandbox_worktree_path("gh-430"))
    register_container("GH-430", "claude-omcc", "finished")
    deep_names = build_deep_tree(stuck)
    good = register_issue_worktree("GH-431", sandbox_worktree_path("gh-431"))
    register_container("GH-431", "claude-omcc", "finished")

    stdout, stderr, status = run_helper("cleanup_finished", "STUB_TOOL_LOG" => tool_log)

    assert status.success?, "a clone that cannot be removed must not abort the cleanup: #{stderr.lines.first(3).join}"
    assert_match(/skipp|could not/i, stdout + stderr)
    # The container row is already gone, so cleanup never sees this clone
    # again: the hint is the registry command, not "run cleanup_finished again".
    assert_includes stdout + stderr, "register_worktree --remove=#{Shellwords.escape(stuck)}"
    refute_includes stdout + stderr, "cleanup_finished again"
    refute_path_exists good, "the second clone is still cleaned up"
    assert_path_exists stuck
    assert_equal 1, SQLite3::Database.new(@database_path).get_first_value("SELECT COUNT(*) FROM worktrees WHERE identifier = 'GH-430'")
  ensure
    remove_deep_tree(stuck, deep_names) if stuck && deep_names
  end

  def test_cleanup_finished_forgets_a_clone_that_is_already_gone
    clone = register_issue_worktree("GH-421", sandbox_worktree_path("gh-421"))
    register_container("GH-421", "claude-omcc", "finished")
    FileUtils.rm_rf(clone)

    cleaned = cleanup_finished

    assert_includes cleaned, "Removed sandbox worktree for GH-421."
    refute worktree_registered?("GH-421")
  end

  def test_cleanup_finished_warns_about_an_unpushed_scratch_branch
    identifier = "scratch-20260810123456-777"
    clone = make_clone(sandbox_worktree_path(identifier), branch: "chore/#{identifier}", remote: :pushed, ahead: true)
    run_helper("register_worktree", identifier, clone)
    register_container(identifier, "claude-omcc", "finished")

    cleaned = cleanup_finished

    assert_match(/unpushed.*chore\/#{identifier}/i, cleaned)
  end

  def test_cleanup_finished_removes_the_per_box_home_volume
    register_issue_worktree("GH-303", sandbox_worktree_path("gh-303"))
    register_container("GH-303", "claude-omcc", "finished")
    container = "pipelines-claude-omcc-gh-303"

    cleaned = cleanup_finished(nil, "STUB_PODMAN_LOG" => podman_log, "STUB_PODMAN_VOLUMES" => "#{container}-home,pipelines-claude-omcc-home")

    assert_includes cleaned, "Removing sandbox volume: #{container}-home"
    assert_equal [ "#{container}-home" ], podman_calls.grep(/\Avolume rm /).map { _1.split.last }
  end

  private

  DEEP_LEVELS = 30
  DEEP_NAME_LENGTH = 200

  # Nests directories under root until the path is far past PATH_MAX, one
  # chdir at a time since no full path can be used. Returns the names.
  def build_deep_tree(root)
    original = Dir.pwd
    Dir.chdir(root)
    names = Array.new(DEEP_LEVELS) { format("%0#{DEEP_NAME_LENGTH}d", _1) }
    names.each do |name|
      Dir.mkdir(name)
      Dir.chdir(name)
    end
    names
  ensure
    Dir.chdir(original)
  end

  def remove_deep_tree(root, names)
    original = Dir.pwd
    Dir.chdir(root)
    depth = 0
    names.each { |name| File.directory?(name) ? (Dir.chdir(name) && depth += 1) : break }
    depth.times do |level|
      Dir.chdir("..")
      Dir.rmdir(names.fetch(depth - level - 1))
    end
  ensure
    Dir.chdir(original)
  end

  # Clones the cleanup must leave alone, registered and finished. Returns
  # { description => path } of what has to survive.
  def refusable_clones
    worktrees = File.dirname(sandbox_worktree_path("x"))
    @symlink_target = make_clone(File.join(@temporary_directory, "elsewhere", "real"))
    link = sandbox_worktree_path("gh-391")
    make_clone(link)
    finish("GH-391", link)
    FileUtils.rm_rf(link)
    File.symlink(@symlink_target, link) # swapped for a symlink after registration

    outside = make_clone(File.join(@temporary_directory, "elsewhere", "gh-392"))
    nested = make_clone(File.join(worktrees, "parent", "gh-393"))
    gitlink = make_clone(sandbox_worktree_path("gh-394"))
    FileUtils.mv(File.join(gitlink, ".git"), File.join(@temporary_directory, "elsewhere", "gitdir"))
    File.symlink(File.join(@temporary_directory, "elsewhere", "gitdir"), File.join(gitlink, ".git"))
    forged = sandbox_worktree_path("gh-395")
    FileUtils.mkdir_p(forged)
    File.write(File.join(forged, ".git"), "gitdir: #{@temporary_directory}/.git/worktrees/gh-395\n")

    { "GH-392" => outside, "GH-393" => nested, "GH-394" => gitlink, "GH-395" => forged }.each { |id, path| finish(id, path) }
    { "a symlinked clone" => link, "a clone outside .sandbox/worktrees" => outside, "a nested clone" => nested,
      "a clone whose .git is a symlink" => gitlink, "a forged linked-worktree file" => forged }
  end

  def podman_log
    @podman_log ||= File.join(@temporary_directory, "podman.log")
  end

  def podman_calls
    File.exist?(podman_log) ? File.readlines(podman_log, chomp: true) : []
  end

  # Runs cleanup_finished, logging the git calls it makes, and returns its
  # output once it has succeeded.
  def cleanup_finished(_worktree_path = nil, environment = {})
    stdout, stderr, status = run_helper("cleanup_finished", { "STUB_TOOL_LOG" => tool_log }.merge(environment))
    assert status.success?, stderr
    stdout
  end

  # Registers a finished container for a worktree path (already created).
  def finish(identifier, path, profile: "claude-omcc")
    run_helper("register_worktree", identifier, path, "--ticket=#{identifier}")
    register_container(identifier, profile, "finished")
  end

  def worktree_registered?(identifier)
    run_helper("get_worktree", identifier).fetch(2).success?
  end
end

# scrub_database empties the listed tables of a copied dev database and rebuilds the file, so neither a live row, an
# overwritten upsert version nor a deleted row survives anywhere in its bytes (GH #268).
class DbHelperScrubDatabaseTest < Minitest::Test
  include DbHelperTestSupport

  MARKER_A = "TOKEN-MARKER-AAAA-7f3a9c".freeze
  MARKER_B = "TOKEN-MARKER-BBBB-51d2e8".freeze
  MARKER_C = "TOKEN-MARKER-CCCC-90bb14".freeze

  def setup
    super
    @scrub_directory = File.join(@temporary_directory, "scrub")
    FileUtils.mkdir_p(@scrub_directory)
    @copy_path = File.join(@scrub_directory, "development.sqlite3")
    @tables_file = File.join(@scrub_directory, "scrubbed_tables")
    File.write(@tables_file, "# tables emptied in clones\n\ngoogle_oauth_tokens\n")
  end

  def test_scrub_database_empties_the_listed_table_and_leaves_no_marker_in_the_file
    build_wal_database

    stdout, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    assert status.success?, "scrub_database failed: #{stderr}"
    assert_equal 0, scalar("SELECT COUNT(*) FROM google_oauth_tokens")
    assert_no_marker_in_database_files
    refute_includes stdout + stderr, MARKER_A
    refute_includes stdout + stderr, MARKER_B
  end

  def test_scrub_database_leaves_no_wal_or_shm_file
    build_wal_database

    _, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    assert status.success?, "scrub_database failed: #{stderr}"
    refute_path_exists "#{@copy_path}-wal"
    refute_path_exists "#{@copy_path}-shm"
  end

  def test_scrub_database_leaves_unlisted_tables_untouched
    build_wal_database

    _, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    assert status.success?, "scrub_database failed: #{stderr}"
    assert_equal [ [ 1, "keep me" ] ], rows("SELECT id, body FROM notes ORDER BY id")
  end

  def test_scrub_database_ignores_a_listed_table_that_does_not_exist
    build_wal_database
    File.write(@tables_file, "no_such_table\n")

    _, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    assert status.success?, "scrub_database failed: #{stderr}"
    assert_equal 1, scalar("SELECT COUNT(*) FROM google_oauth_tokens"), "an unlisted table must keep its rows"
    assert_equal [ [ 1, "keep me" ] ], rows("SELECT id, body FROM notes ORDER BY id")
  end

  def test_scrub_database_rejects_an_invalid_table_name_without_touching_the_database_or_echoing_it
    build_wal_database
    ["notes; DROP TABLE google_oauth_tokens", 'notes"', "1notes", "no-dash", "two words"].each do |invalid|
      File.write(@tables_file, "google_oauth_tokens\n#{invalid}\n")

      stdout, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

      refute status.success?, "#{invalid.inspect} must be rejected"
      assert_includes stderr, @tables_file, "the error must name the tables file"
      refute_includes stdout + stderr, invalid, "the invalid name must not be echoed"
      assert_equal 1, scalar("SELECT COUNT(*) FROM google_oauth_tokens"), "nothing may be deleted when a name is invalid"
      assert_equal [ [ 1, "keep me" ] ], rows("SELECT id, body FROM notes ORDER BY id")
    end
  end

  def test_scrub_database_skips_comments_trailing_comments_and_blank_lines_in_the_tables_file
    build_wal_database
    File.write(@tables_file, "# header\n\n   \n  google_oauth_tokens  # trailing comment, not a table\n\t# indented comment\n")

    _, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    assert status.success?, "scrub_database failed: #{stderr}"
    assert_equal 0, scalar("SELECT COUNT(*) FROM google_oauth_tokens")
    assert_equal [ [ 1, "keep me" ] ], rows("SELECT id, body FROM notes ORDER BY id")
  end

  def test_scrub_database_with_an_empty_tables_file_deletes_nothing
    build_wal_database
    File.write(@tables_file, "# nothing listed\n\n")

    _, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    assert status.success?, "scrub_database failed: #{stderr}"
    assert_equal 1, scalar("SELECT COUNT(*) FROM google_oauth_tokens")
  end

  def test_scrub_database_fails_when_the_tables_file_is_missing
    build_wal_database

    _, stderr, status = run_helper("scrub_database", @copy_path, File.join(@scrub_directory, "absent"))

    refute status.success?
    assert_includes stderr, "No such tables file"
    assert_equal 1, scalar("SELECT COUNT(*) FROM google_oauth_tokens")
  end

  def test_scrub_database_fails_when_the_database_file_is_missing
    missing = File.join(@scrub_directory, "absent.sqlite3")

    _, stderr, status = run_helper("scrub_database", missing, @tables_file)

    refute status.success?
    assert_includes stderr, "No such database file: #{missing}"
    refute_path_exists missing, "scrubbing must not create a database"
  end

  def test_scrub_database_names_the_table_but_not_the_error_text_when_a_delete_fails
    build_wal_database
    database = SQLite3::Database.new(@copy_path)
    database.execute("CREATE TRIGGER block_delete BEFORE DELETE ON google_oauth_tokens " \
                     "BEGIN SELECT RAISE(ABORT, 'trigger-detail-#{MARKER_A}'); END")
    database.close

    stdout, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    refute status.success?, "a failed delete must fail the scrub"
    assert_includes stderr, "Could not empty table google_oauth_tokens"
    assert_includes stderr, @copy_path
    refute_includes stdout + stderr, MARKER_A
  end

  def test_scrub_database_fails_on_a_corrupt_file_without_echoing_its_content
    File.write(@copy_path, "this is not a database #{MARKER_A}")

    stdout, stderr, status = run_helper("scrub_database", @copy_path, @tables_file)

    refute status.success?, "a corrupt database must make scrub_database fail"
    assert_includes stderr, @copy_path, "the error must name the file"
    refute_includes stdout + stderr, MARKER_A
  end

  private

  # WAL mode: the markers sit in the main file, its freelist and the -wal file. The copy is taken while the writer is
  # still open, so the -wal holds frames that were never checkpointed (what a clone gets from a live dev database).
  def build_wal_database
    source = File.join(@temporary_directory, "source.sqlite3")
    database = SQLite3::Database.new(source)
    database.execute("PRAGMA journal_mode = WAL")
    database.execute("PRAGMA wal_autocheckpoint = 0")
    database.execute("CREATE TABLE google_oauth_tokens (id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, token TEXT NOT NULL)")
    database.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)")
    database.execute("INSERT INTO notes (id, body) VALUES (1, 'keep me')")
    database.execute("INSERT INTO google_oauth_tokens (key, token) VALUES ('gmail', ?)", [ MARKER_A ])
    database.execute(
      "INSERT INTO google_oauth_tokens (key, token) VALUES ('gmail', ?) ON CONFLICT(key) DO UPDATE SET token = excluded.token",
      [ MARKER_B ]
    )
    database.execute("INSERT INTO google_oauth_tokens (key, token) VALUES ('drive', ?)", [ MARKER_C ])
    database.execute("DELETE FROM google_oauth_tokens WHERE key = 'drive'")
    %w[ -wal -shm ].each { |suffix| FileUtils.cp("#{source}#{suffix}", "#{@copy_path}#{suffix}") if File.exist?("#{source}#{suffix}") }
    FileUtils.cp(source, @copy_path)
    database.close
    assert_markers_in_database_files
  end

  def database_bytes
    [ @copy_path, "#{@copy_path}-wal" ].select { File.exist?(_1) }.sum("".b) { File.binread(_1) }
  end

  def assert_markers_in_database_files
    bytes = database_bytes
    [ MARKER_A, MARKER_B, MARKER_C ].each { |marker| assert_includes bytes, marker, "the fixture does not hold #{marker}" }
  end

  def assert_no_marker_in_database_files
    bytes = database_bytes
    [ MARKER_A, MARKER_B, MARKER_C ].each { |marker| refute_includes bytes, marker, "#{marker} survived the scrub" }
  end

  def rows(sql)
    database = SQLite3::Database.new(@copy_path)
    database.execute(sql)
  ensure
    database&.close
  end

  def scalar(sql) = rows(sql).dig(0, 0)
end

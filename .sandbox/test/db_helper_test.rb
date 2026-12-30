require "minitest/autorun"
require "base64"
require "fileutils"
require "rbconfig"
require "json"
require "open3"
require "shellwords"
require "sqlite3"
require "tmpdir"
require_relative "sandbox_fixtures"

module DbHelperTestSupport
  DB_HELPER = File.expand_path("../bin/db_helper", __dir__)
  WT_INIT = File.expand_path("../bin/wt-init", __dir__)
  WT_ATTACH = File.expand_path("../bin/wt-attach", __dir__)
  WT_RECREATE = File.expand_path("../bin/wt-recreate", __dir__)
  SANDBOX_NETWORK = File.expand_path("../bin/sandbox-network", __dir__)
  STUB_BIN = File.expand_path("support", __dir__)

  # Fake values. The pipelines 1Password Environment holds the gateway's three credentials, which only
  # `sandbox-network load-credentials` pushes to the gateway, and other secrets that must reach nobody (GH #268).
  GATEWAY_SECRETS = {
    "GH_TOKEN" => "github_pat_test_real_gateway_value", "OPENAI_API_KEY" => "sk-test-real-gateway-openai",
    "MISTRAL_API_KEY" => "test-real-gateway-mistral"
  }.freeze
  OTHER_SECRETS = { "YAHOO_API_KEY" => "test-yahoo-api-key", "RAILS_MASTER_KEY" => "test-rails-master-key-value" }.freeze
  PHANTOM_VALUES = { "GH_TOKEN" => "github_pat_sandbox_phantom", "OPENAI_API_KEY" => "sk-sandbox-phantom", "MISTRAL_API_KEY" => "sandbox-phantom" }.freeze

  GIT_ENVIRONMENT = { "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL }.freeze
  FIXTURE_IDENTITY = %w[-c user.name=fixture -c user.email=fixture@example.com].freeze

  def setup
    @temporary_directory = File.realpath(Dir.mktmpdir("db-helper-test"))
    @database_path = File.join(@temporary_directory, "sandbox.sqlite")
    @home_directory = File.join(@temporary_directory, "home")
    FileUtils.mkdir_p(File.join(@home_directory, ".claude-container"))
    File.write(File.join(@home_directory, ".claude-container", "oauth-token"), "token")
    @sandbox_state = SandboxFixtures.install(@home_directory)
    @podman_state = File.join(@temporary_directory, "podman-state")
    git(@temporary_directory, "init", "-q", "-b", "main")
  end

  def teardown
    # An agent (or a test) may leave directories nobody can enter.
    system("chmod", "-R", "u+rwx", @temporary_directory, err: File::NULL)
    FileUtils.remove_entry(@temporary_directory)
  end

  private

  def git(directory, *arguments)
    output, status = Open3.capture2e(GIT_ENVIRONMENT, "git", *FIXTURE_IDENTITY, *arguments, chdir: directory)
    raise "git #{arguments.join(" ")} failed: #{output}" unless status.success?

    output
  end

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

  def add_legacy_worktree(path, branch)
    git(@temporary_directory, "commit", "-q", "--allow-empty", "-m", "primary")
    FileUtils.mkdir_p(File.dirname(path))
    git(@temporary_directory, "worktree", "add", "-q", "-b", branch, path)
    path
  end

  # The helpers resolve the primary from where they live, so a fixture primary
  # needs its own copy of the toolkit.
  def install_toolkit_in_primary
    sandbox = File.join(@temporary_directory, ".sandbox")
    FileUtils.mkdir_p(sandbox)
    %w[bin gateway].each { FileUtils.cp_r(File.expand_path("../#{_1}", __dir__), File.join(sandbox, _1)) }
    File.symlink(File.expand_path("../profiles", __dir__), File.join(sandbox, "profiles")) unless File.exist?(File.join(sandbox, "profiles"))
    File.join(sandbox, "bin", "wt-init")
  end

  # The fixture primary's own copy of a toolkit script, run the way a user runs it. A script that does not exist
  # yet fails the test here, not with a spawn error.
  def toolkit(name)
    install_toolkit_in_primary unless File.directory?(File.join(@temporary_directory, ".sandbox", "bin"))
    ensure_origin_main
    script = File.join(@temporary_directory, ".sandbox", "bin", name)
    flunk "#{name} does not exist yet: #{script}" unless File.executable?(script)
    script
  end

  # The image is built from the lockfiles on origin/main (sandbox-image), so the fixture primary needs that ref.
  def ensure_origin_main
    return if system("git", "-C", @temporary_directory, "rev-parse", "--verify", "-q", "refs/remotes/origin/main", out: File::NULL, err: File::NULL)

    %w[Gemfile Gemfile.lock package.json pnpm-lock.yaml pnpm-workspace.yaml].each do |file|
      File.write(File.join(@temporary_directory, file), file == "package.json" ? %({"packageManager":"pnpm@11.28.9"}\n) : "# #{file}\n")
    end
    git(@temporary_directory, "add", "Gemfile", "Gemfile.lock", "package.json", "pnpm-lock.yaml", "pnpm-workspace.yaml")
    git(@temporary_directory, "commit", "-q", "-m", "lockfiles")
    git(@temporary_directory, "update-ref", "refs/remotes/origin/main", "HEAD")
  end

  def tool_log
    File.join(@temporary_directory, "tools.log")
  end

  def tool_calls
    return [] unless File.exist?(tool_log)

    File.readlines(tool_log, chomp: true).map { _1.split("\t", 3) }
  end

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

  def worktree_root
    @worktree_root ||= make_clone(sandbox_worktree_path("gh-fixture"), branch: "feat/gh-fixture")
  end

  def sandbox_worktree_path(name)
    File.join(@temporary_directory, ".sandbox", "worktrees", name)
  end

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

  def register_container(identifier, profile = nil, status = nil)
    run_helper("register_container", identifier, *profile)
    run_helper("update_container_status", identifier, status, *(profile && "--profile=#{profile}")) if status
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

  def run_wt_init(*arguments)
    environment = arguments.last.is_a?(Hash) ? arguments.pop : {}
    Open3.capture3(attach_environment.merge(environment), toolkit("wt-init"), *arguments)
  end

  def run_wt_attach(*arguments)
    environment = arguments.last.is_a?(Hash) ? arguments.pop : {}
    Open3.capture3(attach_environment.merge(environment), toolkit("wt-attach"), *arguments)
  end

  def run_recreate(*arguments)
    environment = arguments.last.is_a?(Hash) ? arguments.pop : {}
    Open3.capture3(attach_environment.merge(environment), toolkit("wt-recreate"), *arguments)
  end

  def attach_environment
    {
      "DB_HELPER_DATABASE_PATH" => @database_path,
      "DB_HELPER_REPO_ROOT" => @temporary_directory,
      "HOME" => @home_directory,
      "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}",
      "STUB_PODMAN_STATE_DIR" => @podman_state,
      "STUB_PODMAN_NFT_LOG" => File.join(@temporary_directory, "nft.log"),
      "STUB_GATEWAY_FINGERPRINT" => gateway_fingerprint,
      # attach reads the pipelines Environment by default (load-credentials); the host's own setting never leaks in.
      "STUB_OP_ENVIRONMENTS" => JSON.generate("pipelines" => GATEWAY_SECRETS),
      "SANDBOX_OP_ENVIRONMENT" => nil
    }.merge(ENV.keys.grep(/\AOP_/).to_h { [ _1, nil ] })
  end

  # Keeps the stub's existing gateway matching the current fingerprint so
  # attach tests do not rebuild it.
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

  # The creation of the worktree's box, as opposed to the gateway's `run --detach --name pipelines-sandbox-gateway`.
  def agent_run(calls)
    calls.find { _1.start_with?("run --name pipelines-dev-") }
  end

  def agent_container_name
    "pipelines-dev-#{File.basename(File.realpath(worktree_root))}"
  end

  def launch_config_of(run)
    run[/io\.pipelines\.sandbox\.launch-config=(\S+)/, 1]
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

  # wt-init stops after the setup (--no-attach): the box is what these tests look at.
  def init_logging_podman(identifier, environment = {})
    run_helper("register_worktree", identifier, worktree_root, "--ticket=#{identifier}")
    log = File.join(@temporary_directory, "podman.log")
    initiated = run_wt_init(identifier, "--no-attach", { "STUB_PODMAN_LOG" => log }.merge(environment))
    [ initiated, File.exist?(log) ? File.readlines(log, chomp: true) : [] ]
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
      cleanup_finished cleanup_stale container_port get_container_status get_worktree
      issue_to_branch register_container register_worktree remove_worktree update_container_status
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

  # wt-attach and wt-recreate go through get_worktree: `podman ps` shows box names, `ls` shows clone folders.
  def test_get_worktree_finds_a_worktree_by_its_box_or_clone_folder_name
    identifier = "scratch-20260810123456-444"
    worktree_path = register_scratch_worktree(identifier)
    issue_path = register_issue_worktree("GH-124", sandbox_worktree_path("gh-124-fix-the-thing"))

    assert_success run_helper("get_worktree", "pipelines-dev-#{identifier}"), "#{identifier}\t#{File.realpath(worktree_path)}\t\n"
    assert_success run_helper("get_worktree", "gh-124-fix-the-thing"), "GH-124\t#{File.realpath(issue_path)}\tGH-124\n"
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
    assert_includes retrieved.fetch(1), "wt-init"
    refute_includes retrieved.fetch(1), "init-worktree"
    refute status.fetch(2).success?
  end
end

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

  def test_get_worktree_volumes_names_the_per_box_volumes_wt_init_mounts
    clone = make_clone(sandbox_worktree_path("gh-406"))
    run_helper("register_worktree", "GH-406", clone, "--ticket=GH-406")

    volumes = run_helper("get_worktree", "GH-406", "--volumes=claude-omcc")

    assert_success volumes, "pipelines-claude-omcc-gh-406-bundle-amd64\tpipelines-claude-omcc-gh-406-node-modules-amd64\tpipelines-claude-omcc-gh-406-home\n"
  end

  def test_get_worktree_volumes_names_the_dev_boxes_volumes
    clone = make_clone(sandbox_worktree_path("gh-411"))
    run_helper("register_worktree", "GH-411", clone, "--ticket=GH-411")

    volumes = run_helper("get_worktree", "GH-411", "--volumes=dev")

    assert_success volumes, "pipelines-dev-gh-411-bundle-amd64\tpipelines-dev-gh-411-node-modules-amd64\tpipelines-dev-gh-411-home\n"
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
    assert_includes legacy_result.fetch(1), "wt-init"
    refute_includes legacy_result.fetch(1), "init-worktree"
    refute gone_result.fetch(2).success?
    assert_includes gone_result.fetch(1), "no longer exists"
  end

  private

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
    missing = run_helper("container_port", "GH-130")

    refute missing.fetch(2).success?
    assert_includes missing.fetch(1), "No sandbox container is registered for GH-130 (dev)."
    assert_includes missing.fetch(1), "wt-init"
    refute_includes missing.fetch(1), "init-worktree"
  end

  def test_the_dev_profile_is_the_default_for_every_container_command
    register_issue_worktree("GH-126", File.join(@temporary_directory, "gh-126"))

    registered = run_helper("register_container", "GH-126")
    created = run_helper("get_container_status", "GH-126")
    updated = run_helper("update_container_status", "GH-126", "active")
    explicit = run_helper("get_container_status", "GH-126", "--profile=dev")
    other = run_helper("get_container_status", "GH-126", "--profile=claude-matt")

    assert_success registered, ""
    assert_success created, "created\n"
    assert_success updated, ""
    assert_success explicit, "active\n"
    refute other.fetch(2).success?, "the default registered no legacy profile"
  end

  def test_container_port_defaults_to_the_dev_profile_and_is_stable_per_worktree
    register_issue_worktree("GH-127", File.join(@temporary_directory, "gh-127"))
    register_issue_worktree("GH-128", File.join(@temporary_directory, "gh-128"))
    register_container("GH-127")
    register_container("GH-128")

    first = default_container_port("GH-127")
    again = default_container_port("GH-127")
    other = default_container_port("GH-128")

    assert_equal first, again, "the worktree keeps its port across runs"
    assert_equal first, container_port("GH-127", "dev"), "the default is the dev profile"
    refute_equal first, other, "each worktree has its own port"
    assert_includes 3001..3099, first
  end

  def test_a_legacy_profile_row_keeps_its_port_next_to_the_dev_row
    register_issue_worktree("GH-129", File.join(@temporary_directory, "gh-129"))
    register_container("GH-129", "claude-matt")
    legacy = container_port("GH-129", "claude-matt")
    register_container("GH-129")

    default = default_container_port("GH-129")

    refute_equal legacy, default
    assert_equal legacy, container_port("GH-129", "claude-matt"), "legacy rows are untouched"
  end

  def test_register_container_points_an_unregistered_worktree_at_wt_init
    registered = run_helper("register_container", "GH-131")

    refute registered.fetch(2).success?
    assert_includes registered.fetch(1), "wt-init"
    refute_includes registered.fetch(1), "init-worktree"
  end

  private

  def container_port(identifier, profile)
    stdout, stderr, status = run_helper("container_port", identifier, "--profile=#{profile}")
    assert status.success?, stderr
    Integer(stdout.strip)
  end

  def default_container_port(identifier)
    stdout, stderr, status = run_helper("container_port", identifier)
    assert status.success?, stderr
    Integer(stdout.strip)
  end
end

class DbHelperWtInitTest < Minitest::Test
  include DbHelperTestSupport

  def test_wt_init_marks_the_registered_container_active
    registered = run_helper("register_worktree", "GH-125", worktree_root, "--ticket=GH-125")

    initiated = run_wt_init("GH-125", "--no-attach")
    status = run_helper("get_container_status", "GH-125")

    assert_success registered, ""
    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_success status, "active\n"
  end

  # sqlite-vec publishes no gem Linux Ruby on arm64 can select, so sandboxes
  # run as amd64 (Rosetta on Apple Silicon) with per-arch images and volumes.
  def test_wt_init_builds_and_runs_the_sandbox_as_amd64
    initiated, calls = init_logging_podman("GH-132", "STUB_PODMAN_IMAGE_MISSING" => "true")
    builds = calls.select { _1.start_with?("build ") }
    build = builds.first

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_equal 1, builds.size, "only the agent image builds while the gateway is current"
    assert_includes build, "--platform linux/amd64"
    assert_match %r{--tag pipelines-dev-agent-amd64:\h{64}}, build
    assert_includes build, "--build-context deps="
    assert_includes build, "--build-context lib="
    assert_amd64_run(agent_run(calls))
  end

  # Claude Code keys its project state by path, so the clone is mounted where
  # the host sees it; the primary's .git is not mounted at all.
  def test_wt_init_mounts_the_worktree_at_its_host_path
    worktree_path = File.realpath(worktree_root)
    initiated, calls = init_logging_podman("GH-133")
    run = agent_run(calls)

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_includes run, "--workdir #{worktree_path}"
    assert_includes run, "type=bind,src=#{worktree_path},dst=#{worktree_path}"
    assert_includes run, "SANDBOX_WORKSPACE=#{worktree_path}"
    refute_includes run, "/workspace"
  end

  def test_wt_init_mounts_nothing_of_the_primary_checkout
    clone = File.realpath(worktree_root)
    initiated, calls = init_logging_podman("GH-133")
    mounts = agent_run(calls).scan(/--mount (\S+)/).flatten
    binds = mounts.map { |mount| mount.split(",").to_h { |pair| pair.split("=", 2).then { |key, value| [ key, value ] } } }.select { _1["type"] == "bind" }

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_path_exists File.join(@temporary_directory, ".git"), "the fixture primary must have a .git to leak"
    assert clone.start_with?("#{@temporary_directory}/.sandbox/worktrees/"), "the fixture clone must sit inside the primary"
    assert_equal [ clone, File.join(@sandbox_state, "ca", "ca-cert.pem"), File.join(@home_directory, ".claude-container", "oauth-token") ].sort,
                 binds.map { _1.fetch("src") }.sort, "only the clone, the CA certificate and the auth token may be bind-mounted"
    binds.each { refute_match(%r{(?:\A|/)\.git(?:/|\z)}, _1.fetch("src").delete_prefix(clone), "no .git bind mount") }
  end

  # One long-lived box: detached, with an init as PID 1 and the entrypoint baked into the image.
  def test_wt_init_creates_one_detached_box_with_an_init_and_no_terminal
    initiated, calls = init_logging_podman("GH-136")
    run = agent_run(calls)

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert run, "the box was not created: #{calls}"
    before_boundary = run.split(" -- ").first
    assert_includes before_boundary, " --detach"
    assert_includes before_boundary, " --init"
    refute_includes before_boundary, "--interactive"
    refute_includes before_boundary, "--tty"
    assert_match(%r{--publish 127\.0\.0\.1:30\d\d:3000}, run)
    assert_includes run, "BINDING=0.0.0.0"
  end

  def test_wt_init_refuses_a_legacy_linked_worktree
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-180"), "feat/gh-180")
    run_helper("register_worktree", "GH-180", legacy, "--ticket=GH-180")
    log = File.join(@temporary_directory, "podman.log")

    initiated = run_wt_init("GH-180", "STUB_PODMAN_LOG" => log)

    refute initiated.fetch(2).success?, "wt-init must refuse a linked worktree: #{initiated.first}"
    assert_includes initiated.fetch(1), "wt-init"
    assert_nil agent_run(File.exist?(log) ? File.readlines(log, chomp: true) : []), "nothing may be launched"
  end

  def test_profiles_and_the_reserved_sandbox_name_are_not_a_wt_init_option
    run_helper("register_worktree", "GH-170", worktree_root, "--ticket=GH-170")
    log = File.join(@temporary_directory, "podman.log")

    [ "--profile=sandbox", "--profile=pi", "--codex" ].each do |option|
      initiated = run_wt_init("GH-170", option, "STUB_PODMAN_LOG" => log)

      refute initiated.fetch(2).success?, option
      assert_nil agent_run(File.exist?(log) ? File.readlines(log, chomp: true) : []), option
    end
  end

  # The agent writes the clone's .git/config and hooks; running git, mise or
  # bundle in it on the host would run them there.
  def test_wt_init_and_recreate_run_nothing_inside_the_clone
    clone = File.realpath(worktree_root)
    run_helper("register_worktree", "GH-182", clone, "--ticket=GH-182")

    initiated = run_wt_init("GH-182", "--no-attach", "STUB_TOOL_LOG" => tool_log)
    recreated = run_recreate("GH-182", "--no-attach", "--dry-run", "STUB_TOOL_LOG" => tool_log)

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert recreated.fetch(2).success?, recreated.fetch(1)
    assert_empty tool_calls_in(clone), "host tools ran inside the clone"
  end

  # Nothing an agent writes to its home should survive into another box; the whole /root is the box's own volume.
  def test_wt_init_mounts_a_per_box_home_and_no_shared_pnpm_store
    initiated, calls = init_logging_podman("GH-183")
    run = agent_run(calls)

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_includes run, "type=volume,src=#{agent_container_name}-home,dst=/root"
    refute_includes run, "dst=/root/.claude"
    refute_includes run, "/pnpm/store"
    refute_includes run, "pipelines-sandbox-pnpm-store"
  end

  # cwd and latest resolution stay with wt-attach and wt-recreate; wt-init takes an issue or a registered name.
  def test_wt_attach_without_an_identifier_uses_the_clone_it_runs_in_or_the_latest
    here = register_issue_worktree("GH-190", sandbox_worktree_path("gh-190"))
    latest = register_issue_worktree("GH-191", sandbox_worktree_path("gh-191"))
    nested = File.join(here, "app", "models")
    FileUtils.mkdir_p(nested)
    FileUtils.mkdir_p(File.join(@temporary_directory, "docs"))
    log = File.join(@temporary_directory, "podman.log")

    { "GH-190" => nested, "GH-191" => File.join(@temporary_directory, "docs") }.each do |identifier, directory|
      container = "pipelines-dev-#{identifier.downcase}"
      FileUtils.rm_rf(@podman_state)
      FileUtils.rm_f(log)
      initiated = run_wt_init(identifier, "--no-attach", "STUB_PODMAN_LOG" => log)
      assert initiated.fetch(2).success?, initiated.fetch(1)

      attached = Open3.capture3(attach_environment.merge("STUB_PODMAN_LOG" => log), toolkit("wt-attach"), chdir: directory)

      assert attached.fetch(2).success?, attached.fetch(1)
      session = File.readlines(log, chomp: true).find { _1.start_with?("exec ") && _1.include?("claude-session") }
      assert session, "no session was started from #{directory}"
      assert_includes session, "#{container} claude-session"
    end
    assert_path_exists latest
  end

  # The launch config is a hash of what the box is created with, not of the script's bytes: a comment edit
  # (or an agent's edit of the clone's copy) must not recreate every box.
  def test_the_launch_config_follows_the_run_arguments_not_the_script_bytes
    run_helper("register_worktree", "GH-193", worktree_root, "--ticket=GH-193")
    script = toolkit("wt-init")
    log = File.join(@temporary_directory, "podman.log")
    first = launch_config_of(agent_run(init_logging_podman("GH-193", "STUB_PODMAN_LOG" => log).last))

    FileUtils.rm_rf(@podman_state)
    File.write(script, "#{File.read(script)}\n# a comment only\n")
    FileUtils.rm_f(log)
    same = launch_config_of(agent_run(init_logging_podman("GH-193", "STUB_PODMAN_LOG" => log).last))

    FileUtils.rm_rf(@podman_state)
    FileUtils.rm_f(log)
    changed = launch_config_of(agent_run(init_logging_podman("GH-193", "STUB_PODMAN_LOG" => log, "SANDBOX_MEMORY" => "7g").last))

    assert first, "no launch-config label"
    assert_equal first, same
    refute_equal first, changed, "different run arguments are a different launch config"
  end

  def test_the_wt_scripts_and_sandbox_image_copies_inside_a_clone_refuse_to_run
    clone = make_clone(sandbox_worktree_path("gh-192"))
    FileUtils.mkdir_p(File.join(clone, ".sandbox"))
    FileUtils.cp_r(File.expand_path("../bin", __dir__), File.join(clone, ".sandbox", "bin"))

    %w[wt-init wt-attach wt-recreate wt-remove wt-cleanup sandbox-image].each do |script|
      path = File.join(clone, ".sandbox", "bin", script)
      assert File.executable?(path), "#{script} does not exist yet"
      _, stderr, status = Open3.capture3(attach_environment, path, "GH-192")

      refute status.success?, script
      assert_includes stderr, "primary checkout", script
    end
  end

  def test_recreate_removes_exactly_the_volumes_wt_init_mounts
    initiated, calls = init_logging_podman("GH-184")
    mounted = agent_run(calls).scan(/type=volume,src=([^,\s]+)/).flatten
    recreated = run_recreate("GH-184", "--dry-run")
    removed = recreated.first.scan(/would run: podman volume rm (\S+)/).flatten

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert recreated.fetch(2).success?, recreated.fetch(1)
    assert_equal mounted.sort, removed.sort
  end

  # A cgroup cap keeps an overrun (e.g. steep workers) inside one sandbox
  # instead of triggering a VM-wide OOM that kills other sessions' agents.
  def test_wt_init_caps_the_container_memory_at_4g_unless_told_otherwise
    run_helper("register_worktree", "GH-132", worktree_root, "--ticket=GH-132")
    log = File.join(@temporary_directory, "podman.log")

    run_wt_init("GH-132", "--no-attach", "STUB_PODMAN_LOG" => log)
    FileUtils.rm_f(agent_state_path) # the first container would be kept, not relaunched
    run_wt_init("GH-132", "--no-attach", "STUB_PODMAN_LOG" => log, "SANDBOX_MEMORY" => "5g")
    default_run, overridden_run = File.readlines(log, chomp: true).select { _1.start_with?("run --name pipelines-dev-") }

    assert_includes default_run, "--memory 4g"
    assert_includes overridden_run, "--memory 5g"
  end

  private

  def assert_amd64_run(run)
    assert_includes run, "--platform linux/amd64"
    assert_match %r{src=pipelines-dev-[a-z0-9-]+-bundle-amd64,dst=/bundle}, run
    assert_match %r{src=pipelines-dev-[a-z0-9-]+-node-modules-amd64,dst=#{Regexp.escape(File.realpath(worktree_root))}/node_modules}, run
  end
end

class DbHelperWtAttachTest < Minitest::Test
  include DbHelperTestSupport

  def test_wt_attach_starts_the_session_in_the_box_wt_init_made_without_warnings
    init_logging_podman("GH-185")
    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)

    attached = run_wt_attach("GH-185", "STUB_PODMAN_LOG" => log)
    calls = File.readlines(log, chomp: true)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert(calls.any? { _1.start_with?("exec ") && _1.end_with?("#{agent_container_name} claude-session GH-185") }, calls.inspect)
    assert_nil agent_run(calls), "attach never creates a box"
    refute_match(/stale|wt-recreate|not ready/i, attached.fetch(1))
  end

  def test_wt_attach_to_a_box_made_for_another_egress_config_warns_and_keeps_it
    init_logging_podman("GH-186")
    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)
    SandboxFixtures.write_ca(File.join(@sandbox_state, "ca"))
    @gateway_fingerprint = nil

    attached = run_wt_attach("GH-186", "STUB_PODMAN_LOG" => log)
    calls = File.readlines(log, chomp: true)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_includes attached.fetch(1), "wt-recreate"
    assert_nil calls.find { _1.start_with?("run ", "rm ", "stop ", "container rm", "container stop") }, calls.inspect
    assert(calls.any? { _1.include?("claude-session") }, calls.inspect)
  end

  def test_wt_attach_without_a_box_says_to_run_wt_init
    run_helper("register_worktree", "GH-187", worktree_root, "--ticket=GH-187")
    log = File.join(@temporary_directory, "podman.log")

    attached = run_wt_attach("GH-187", "STUB_PODMAN_LOG" => log)
    calls = File.exist?(log) ? File.readlines(log, chomp: true) : []

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "wt-init"
    assert_nil agent_run(calls)
    assert_empty calls.grep(/\A(?:start|run|rm|stop)\b/)
  end

  def test_wt_attach_refuses_a_legacy_linked_worktree
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-188"), "feat/gh-188")
    run_helper("register_worktree", "GH-188", legacy, "--ticket=GH-188")

    attached = run_wt_attach("GH-188")

    refute attached.fetch(2).success?, "attach must refuse a linked worktree: #{attached.first}"
    assert_includes attached.fetch(1), "wt-init"
  end

  def test_wt_attach_marks_nothing_and_refuses_to_run_without_credentials
    init_logging_podman("GH-189")
    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)

    attached = run_wt_attach("GH-189", "STUB_PODMAN_LOG" => log, "STUB_OP_FAILURE" => "true")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), 'eval "$(op signin)"'
    refute_path_exists log, "podman ran after a failed credential read"
  end
end

class DbHelperWtRecreateTest < Minitest::Test
  include DbHelperTestSupport

  def test_recreate_refuses_a_legacy_linked_worktree
    legacy = add_legacy_worktree(sandbox_worktree_path("gh-181"), "feat/gh-181")
    run_helper("register_worktree", "GH-181", legacy, "--ticket=GH-181")

    recreated = run_recreate("GH-181", "--dry-run")

    refute recreated.fetch(2).success?, "recreate must refuse a linked worktree: #{recreated.first}"
    assert_includes recreated.fetch(1), "wt-init"
  end

  def test_recreate_takes_no_profile
    run_helper("register_worktree", "GH-171", worktree_root, "--ticket=GH-171")

    [ "--profile=sandbox", "--profile=dev", "--profile=pi" ].each do |option|
      recreated = run_recreate("GH-171", option, "--dry-run")

      refute recreated.fetch(2).success?, option
    end
  end

  def test_dry_run_names_the_box_its_volumes_and_the_uncached_rebuild_and_changes_nothing
    initiated, calls = init_logging_podman("GH-194")
    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)
    clone = File.realpath(worktree_root)

    recreated = run_recreate("GH-194", "--dry-run", "STUB_PODMAN_LOG" => log, "STUB_TOOL_LOG" => tool_log)
    after = File.exist?(log) ? File.readlines(log, chomp: true) : []

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_equal 1, calls.count { _1.start_with?("run --name pipelines-dev-") }
    assert recreated.fetch(2).success?, recreated.fetch(1)
    assert_includes recreated.first, "pipelines-dev-#{File.basename(clone)}"
    assert_match(/would run: \S*sandbox-image build --no-cache/, recreated.first)
    refute_includes recreated.first, "claude-matt"
    assert_empty after.grep(/\A(?:container )?(?:rm|stop)\b|\Avolume rm|\Abuild /), "a dry run changes nothing"
  end

  def test_keep_image_skips_the_rebuild
    init_logging_podman("GH-195")

    recreated = run_recreate("GH-195", "--keep-image", "--dry-run")

    assert recreated.fetch(2).success?, recreated.fetch(1)
    refute_match(/sandbox-image build/, recreated.first)
  end

  def test_recreate_replaces_the_box_through_wt_init_and_never_touches_legacy_resources
    init_logging_podman("GH-196")
    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)
    legacy = "pipelines-claude-matt-#{File.basename(File.realpath(worktree_root))}"

    recreated = run_recreate("GH-196", "--no-attach", "STUB_PODMAN_LOG" => log,
                                       "STUB_PODMAN_VOLUMES" => "#{legacy}-home,#{legacy}-bundle-amd64")
    calls = File.readlines(log, chomp: true)

    assert recreated.fetch(2).success?, recreated.fetch(1)
    assert(calls.any? { _1.match?(/\A(?:container )?rm\b.*#{agent_container_name}/) }, calls.inspect)
    assert(calls.any? { _1.start_with?("build ") && _1.include?("--no-cache") }, calls.inspect)
    assert_equal 1, calls.count { _1.start_with?("run --name #{agent_container_name} ") }, "wt-init created the new box"
    assert_empty calls.grep(/claude-matt/).reject { _1.include?("inspect") }, "legacy containers, volumes and images remain as they are"
    refute(calls.any? { _1.include?("claude-session") }, "--no-attach stops after the setup")
  end
end

# wt-init and wt-attach never sign in and never hand an agent a 1Password value (GH #268, R1-R3): `sandbox-network
# load-credentials` reads the Environment on the host, pushes the gateway's three credentials to the gateway
# and checks them. The agent holds only the phantoms.
class DbHelperWtInitCredentialsTest < Minitest::Test
  include DbHelperTestSupport

  ENVIRONMENT_SECRETS = GATEWAY_SECRETS.merge(OTHER_SECRETS).freeze

  # R1 (rewrites the by-name passing test): the Environment holds the three credentials and two more secrets;
  # none of them reaches the agent, by name, by value or through the environment podman is given.
  def test_wt_init_gives_the_agent_no_environment_value
    attached, calls = init_with_environment("GH-134", ENVIRONMENT_SECRETS)
    run = agent_run(calls)
    environment = podman_environment.to_h { _1.split("=", 2) }

    assert attached.fetch(2).success?, attached.fetch(1)
    assert run, "the agent was not launched: #{calls}"
    refute_match(/--env (?:YAHOO_API_KEY|RAILS_MASTER_KEY)\b/, run)
    assert_equal PHANTOM_VALUES, environment.slice(*GATEWAY_SECRETS.keys)
    assert_empty environment.keys & OTHER_SECRETS.keys
    ENVIRONMENT_SECRETS.each_value do |value|
      [ value, Base64.strict_encode64(value) ].each do |form|
        [ calls.join("\n"), File.read(podman_environment_log), attached.fetch(0), attached.fetch(1), File.read(op_log) ].each do |text|
          refute_includes text, form
        end
      end
    end
  end

  # R1 (rewrites the invalid-name refusal): names that used to be refused are now just ignored, since nothing
  # but the three capture names is ever read.
  def test_wt_init_ignores_secrets_with_unusual_names_instead_of_refusing_or_passing_them
    marker = File.join(@temporary_directory, "bash-env-sourced")
    File.write(bash_env = File.join(@temporary_directory, "bash-env"), "touch #{marker}\n")
    secrets = GATEWAY_SECRETS.merge("BAD-NAME" => "test-bad", "BASH_ENV" => bash_env, "HOME" => "/tmp/elsewhere", "OP_SERVICE_ACCOUNT_TOKEN" => "ops_test_leak",
                                    "HTTPS_PROXY" => "http://override.invalid", "https_proxy" => "override")
    attached, calls = init_with_environment("GH-138", secrets)
    run = agent_run(calls)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert run, "the agent was not launched: #{calls}"
    refute_path_exists marker
    refute_match(/--env (?:BAD-NAME|BASH_ENV|HOME|OP_SERVICE_ACCOUNT_TOKEN)\b/, run)
    environment = podman_environment.to_h { _1.split("=", 2) }
    refute_includes environment.values.join, "override"
    assert_empty environment.keys.grep(/\AOP_/)
  end

  # R1 (rewrites the skip-the-gateway-credentials test): the real values reach the gateway's store, never the agent.
  def test_wt_init_gives_the_real_gateway_credentials_to_the_gateway_only
    attached, calls = init_with_environment("GH-250", ENVIRONMENT_SECRETS)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_equal GATEWAY_SECRETS, pushed_values
    assert_equal PHANTOM_VALUES, podman_environment.to_h { _1.split("=", 2) }.slice(*GATEWAY_SECRETS.keys)
    GATEWAY_SECRETS.each_value { refute_includes calls.join("\n"), _1 }
    assert_equal 1, calls.count { _1.start_with?("exec -i pipelines-sandbox-gateway gateway-cred-store ") }
  end

  # wt-init reads 1Password and then drops the OP_* variables (the op session with them) before it hands over
  # to wt-attach; a second read there would fail on a signed-in host. wt-attach trusts that handover only.
  def test_wt_init_hands_over_to_wt_attach_with_one_1password_read
    run_helper("register_worktree", "GH-254", worktree_root, "--ticket=GH-254")
    environment = environment_for(ENVIRONMENT_SECRETS, "STUB_OP_REQUIRE_SESSION" => "true", "OP_SESSION_my" => "signed-in")

    _, stderr, status = run_wt_init("GH-254", environment)

    assert status.success?, stderr
    assert_equal 1, File.readlines(op_log).size, "only wt-init reads 1Password"
    assert_equal GATEWAY_SECRETS, pushed_values
  end

  def test_credentials_are_pushed_on_the_launch_restart_and_attach_paths
    init_with_environment("GH-140", ENVIRONMENT_SECRETS)
    assert_equal GATEWAY_SECRETS, pushed_values, "launch"

    { "exited" => "restart", "running" => "attach" }.each do |status, path|
      set_agent_status(status)
      FileUtils.rm_f(stdin_log)
      again = path == "restart" ? run_wt_init("GH-140", "--no-attach", environment_for(ENVIRONMENT_SECRETS)) : run_wt_attach("GH-140", environment_for(ENVIRONMENT_SECRETS))

      assert again.fetch(2).success?, "#{path}: #{again.fetch(1)}"
      assert_equal GATEWAY_SECRETS, pushed_values, path
    end
  end

  # The Environment is not part of the agent's launch config: rotating any secret replaces no agent.
  def test_changing_any_environment_secret_keeps_the_agent_launch_config
    first = launch_config_for("GH-251", ENVIRONMENT_SECRETS)
    second = launch_config_for("GH-252", ENVIRONMENT_SECRETS.transform_values { "rotated-#{_1}" })
    third = launch_config_for("GH-253", ENVIRONMENT_SECRETS.merge("YAHOO_API_KEY" => "changed"))

    assert_equal first, second
    assert_equal first, third
    assert_match(/\Aio\.pipelines\.sandbox\.launch-config=\h+\z/, first, "the tag has no 1Password part")
  end

  # D2 (rewrites the unreadable-environment test): attach stops before it touches anything.
  def test_wt_init_stops_before_touching_anything_when_op_cannot_be_read
    attached, calls = init_with_environment("GH-135", {}, "STUB_OP_FAILURE" => "true")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), 'eval "$(op signin)"'
    assert_empty calls, "podman ran: #{calls}"
    refute run_helper("get_container_status", "GH-135").fetch(2).success?, "the container was registered"
    refute_path_exists File.join(@temporary_directory, "nft.log")
    refute_path_exists File.join(@sandbox_state, "lock")
  end

  def test_wt_init_stops_before_touching_anything_when_op_is_not_installed
    bin = File.join(@temporary_directory, "no-op-bin")
    FileUtils.mkdir_p(bin)
    File.symlink(File.join(STUB_BIN, "podman"), File.join(bin, "podman"))
    File.symlink(RbConfig.ruby, File.join(bin, "ruby"))
    attached, calls = init_with_environment("GH-139", {}, "PATH" => "#{bin}:/usr/bin:/bin")

    refute attached.fetch(2).success?
    assert_includes attached.fetch(1), "op is not installed"
    assert_empty calls
    refute run_helper("get_container_status", "GH-139").fetch(2).success?
  end

  def test_wt_init_reconciles_the_gateway_before_the_image_check_and_the_build
    attached, calls = init_with_environment("GH-141", ENVIRONMENT_SECRETS, "STUB_PODMAN_IMAGE_MISSING" => "true")
    firewall = calls.index { _1.start_with?("machine ssh") }
    image = calls.index { _1.start_with?("image exists") }
    build = calls.index { _1.start_with?("build ") }

    assert attached.fetch(2).success?, attached.fetch(1)
    assert firewall, "the firewall was never applied: #{calls}"
    assert_operator firewall, :<, image, "the image was checked before the gateway was reconciled"
    assert_operator firewall, :<, build
    assert_operator calls.index { _1.start_with?("exec -i") }, :<, image
  end

  # A leftover session in the caller's environment reaches op only; attach's own podman calls drop it too.
  def test_wt_init_hands_podman_no_op_variables
    op_env_log = File.join(@temporary_directory, "podman-op-env.log")
    attached, = init_with_environment("GH-142", GATEWAY_SECRETS, "OP_SESSION_stub" => "session-sentinel", "STUB_PODMAN_OP_ENV_LOG" => op_env_log)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_equal [], File.readlines(op_env_log, chomp: true), "podman saw OP_* variables"
  end

  # The boundary: nothing after `--` can be read as a podman flag.
  def test_wt_init_passes_the_boundary_just_before_the_image
    attached, calls = init_with_environment("GH-143", GATEWAY_SECRETS)
    run = agent_run(calls)

    assert attached.fetch(2).success?, attached.fetch(1)
    assert_match(/ -- pipelines-dev-agent-amd64:\h{64}\z/, run)
    assert_equal 1, run.scan(" -- ").size
  end

  private

  def stdin_log = File.join(@temporary_directory, "podman-stdin.log")
  def op_log = File.join(@temporary_directory, "op.log")

  def environment_for(secrets, extra = {})
    {
      "SANDBOX_OP_ENVIRONMENT" => "pipelines",
      "STUB_OP_ENVIRONMENTS" => JSON.generate("pipelines" => secrets),
      "STUB_OP_LOG" => op_log,
      "STUB_PODMAN_ENV_LOG" => podman_environment_log,
      "STUB_PODMAN_STDIN_LOG" => stdin_log,
      "STUB_PODMAN_LOG" => File.join(@temporary_directory, "podman.log")
    }.merge(extra)
  end

  # Registers the worktree and attaches with the Environment set explicitly, as a user's shell would.
  def init_with_environment(identifier, secrets, extra = {})
    init_logging_podman(identifier, environment_for(secrets, extra))
  end

  def launch_config_for(identifier, secrets)
    attached, calls = init_with_environment(identifier, secrets)
    assert attached.fetch(2).success?, attached.fetch(1)
    agent_run(calls)[/io\.pipelines\.sandbox\.launch-config=\S+/]
  end

  def podman_environment_log
    File.join(@temporary_directory, "podman-env.log")
  end

  def podman_environment
    File.read(podman_environment_log).split("\0")
  end

  # NAME => decoded value for each "NAME BASE64" line the gateway received.
  def pushed_values
    lines = File.exist?(stdin_log) ? File.readlines(stdin_log, chomp: true) : []
    lines.reject { _1.start_with?("END ") }.to_h { |line| line.split(" ", 2).then { |name, encoded| [ name, Base64.strict_decode64(encoded) ] } }
  end
end

class DbHelperWtInitGatewayTest < Minitest::Test
  include DbHelperTestSupport

  def test_wt_init_reconciles_the_gateway_before_inspecting_the_container
    initiated, calls = init_logging_podman("GH-150")
    firewall = calls.index { _1.start_with?("machine ssh") }
    status_inspect = calls.index { _1.include?("inspect") && _1.include?(".State.Status") && _1.end_with?(agent_container_name) }

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert firewall, "the nft ruleset was never applied: #{calls}"
    assert status_inspect, "the container status was never inspected: #{calls}"
    assert_operator firewall, :<, status_inspect
  end

  def test_the_restart_and_attach_paths_reconcile_first
    init_logging_podman("GH-151")
    log = File.join(@temporary_directory, "podman.log")

    set_agent_status("exited")
    File.delete(log)
    restarted = run_wt_init("GH-151", "--no-attach", "STUB_PODMAN_LOG" => log)
    restart_calls = File.readlines(log, chomp: true)

    set_agent_status("running")
    File.delete(log)
    reattached = run_wt_attach("GH-151", "STUB_PODMAN_LOG" => log)
    attach_calls = File.readlines(log, chomp: true)

    assert restarted.fetch(2).success?, restarted.fetch(1)
    assert reattached.fetch(2).success?, reattached.fetch(1)
    assert_applied_before(restart_calls) { _1 == "start #{agent_container_name}" }
    assert_applied_before(attach_calls) { _1.start_with?("exec ") && _1.include?("claude-session") }
  end

  def test_wt_init_launches_through_the_gateway
    environment_log = File.join(@temporary_directory, "podman-env.log")
    initiated, calls = init_logging_podman("GH-152", "STUB_PODMAN_ENV_LOG" => environment_log)
    run = agent_run(calls)
    environment = File.exist?(environment_log) ? File.read(environment_log).split("\0").to_h { _1.split("=", 2) } : {}

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert run, "the agent was not launched: #{calls}"
    [
      "--network pipelines-sandbox-net", "--dns=127.0.0.1", "--add-host sandbox-gateway:10.89.7.2",
      "--cap-drop ALL", "--cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID", "--pids-limit 2048",
      "--security-opt no-new-privileges", "--restart=no", "--http-proxy=false",
      "dst=/run/sandbox-ca.crt,ro", "--detach", "--init"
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
  def test_wt_init_never_passes_a_leftover_gh_token_to_podman
    SandboxFixtures.write_secret(File.join(@sandbox_state, "gh-token"), "github_pat_real\n")
    environment_log = File.join(@temporary_directory, "podman-env.log")
    initiated, calls = init_logging_podman("GH-155", "STUB_PODMAN_ENV_LOG" => environment_log)

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert agent_run(calls), "the agent was not launched: #{calls}"
    refute_includes File.read(environment_log), "github_pat_real"
    refute_includes calls.join("\n"), "github_pat_real"
    assert_includes File.read(environment_log), "GH_TOKEN=github_pat_sandbox_phantom\0"
  end

  def test_wt_init_no_longer_asks_host_gh_for_a_token
    bin = File.join(@temporary_directory, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), "#!/usr/bin/env bash\necho \"$*\" >> \"#{@temporary_directory}/gh-calls\"\nexit 1\n")
    File.chmod(0o755, File.join(bin, "gh"))
    run_helper("register_worktree", "GH-153", worktree_root, "--ticket=GH-153")

    initiated = run_wt_init("GH-153", "--no-attach", "PATH" => "#{bin}:#{STUB_BIN}:#{ENV.fetch("PATH")}")

    assert initiated.fetch(2).success?, initiated.fetch(1)
    refute_path_exists File.join(@temporary_directory, "gh-calls")
    refute_includes initiated.fetch(1), "gh auth login"
  end

  # A new CA replaces a stopped box; a gateway policy edit (not part of the agent's launch config) does not.
  # A running box is never replaced under the user's feet: it is warned about.
  def test_the_launch_config_follows_the_ca_not_the_policy
    init_logging_podman("GH-154")
    first = agent_labels.fetch("io.pipelines.sandbox.launch-config")

    SandboxFixtures.write_ca(File.join(@sandbox_state, "ca"))
    @gateway_fingerprint = nil
    set_agent_status("exited")
    replaced = run_wt_init("GH-154", "--no-attach")
    second = agent_labels.fetch("io.pipelines.sandbox.launch-config")

    assert replaced.fetch(2).success?, replaced.fetch(1)
    refute_equal first, second, "a new CA must replace the stopped agent"

    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)
    set_agent_status("exited")
    restarted = run_wt_init("GH-154", "--no-attach", "STUB_PODMAN_LOG" => log, "STUB_GATEWAY_FINGERPRINT" => "policy-edited")
    calls = File.readlines(log, chomp: true)

    assert restarted.fetch(2).success?, restarted.fetch(1)
    assert_equal second, agent_labels.fetch("io.pipelines.sandbox.launch-config")
    assert_nil agent_run(calls), "the agent must not be recreated: #{calls}"
    assert_includes calls, "start #{agent_container_name}"
  end

  def test_a_running_box_with_an_old_ca_is_warned_about_and_never_replaced
    init_logging_podman("GH-156")
    SandboxFixtures.write_ca(File.join(@sandbox_state, "ca"))
    @gateway_fingerprint = nil
    log = File.join(@temporary_directory, "podman.log")
    FileUtils.rm_f(log)

    initiated = run_wt_init("GH-156", "--no-attach", "STUB_PODMAN_LOG" => log)
    calls = File.readlines(log, chomp: true)

    assert initiated.fetch(2).success?, initiated.fetch(1)
    assert_includes initiated.fetch(1), "wt-recreate"
    assert_nil calls.find { _1.start_with?("run ", "rm ", "stop ", "start ", "container rm", "container stop") }, calls.inspect
  end

  def test_wt_init_refuses_to_launch_without_the_egress_prerequisites
    {
      "missing CA" => -> { FileUtils.rm_rf(File.join(@sandbox_state, "ca")) },
      "CA key readable by others" => -> { File.chmod(0o644, File.join(@sandbox_state, "ca", "ca-key.pem")) },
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

      initiated, calls = init_logging_podman(identifier, environment)

      refute initiated.fetch(2).success?, "#{description}: wt-init must refuse"
      assert_nil agent_run(calls), "#{description}: nothing may be launched"
      refute run_helper("get_container_status", identifier).fetch(2).success?, "#{description}: a refused wt-init must leave the registry unchanged"
      File.delete(File.join(@temporary_directory, "podman.log")) if File.exist?(File.join(@temporary_directory, "podman.log"))
    end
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

  def assert_applied_before(calls, &action)
    firewall = calls.index { _1.start_with?("machine ssh") }
    index = calls.index(&action)

    assert index, "the expected podman call never happened: #{calls}"
    assert firewall, "the nft ruleset was never applied: #{calls}"
    assert_operator firewall, :<, index
  end
end

# Shared by the wt-remove and wt-cleanup tests: boxes live in the podman stub's state.
module DbHelperBoxSupport
  private

  def seed_box(name, status = "running", labels: { "io.pipelines.sandbox.egress" => "gateway" })
    FileUtils.mkdir_p(File.join(@podman_state, "containers"))
    File.write(File.join(@podman_state, "containers", "#{name}.json"), JSON.generate(
      "Name" => name, "Id" => name, "State" => { "Status" => status }, "Config" => { "Labels" => labels }, "NetworkIPs" => {}
    ))
  end

  def box_exists?(name) = File.exist?(File.join(@podman_state, "containers", "#{name}.json"))

  # A file on the box's home volume, as `podman cp` in the stub reads it.
  def seed_home_file(box, path, content = "{}\n")
    file = File.join(@podman_state, "homes", box, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, content)
    file
  end

  def box_environment(extra = {})
    { "STUB_PODMAN_STATE_DIR" => @podman_state, "STUB_PODMAN_LOG" => podman_log, "STUB_TOOL_LOG" => tool_log }.merge(extra)
  end

  def registry_count(table, identifier)
    SQLite3::Database.new(@database_path).get_first_value("SELECT COUNT(*) FROM #{table} WHERE identifier = ?", [ identifier ])
  end

  def podman_log = @podman_log ||= File.join(@temporary_directory, "podman.log")

  def podman_calls = File.exist?(podman_log) ? File.readlines(podman_log, chomp: true) : []
end

# wt-remove: exactly one worktree, everything it owns, and nothing else (no images, no other worktree).
class DbHelperRemoveWorktreeTest < Minitest::Test
  include DbHelperTestSupport
  include DbHelperBoxSupport

  def test_removes_the_box_volumes_clone_and_registry_rows_of_one_worktree_and_keeps_images
    clone = register_issue_worktree("GH-500", sandbox_worktree_path("gh-500"))
    register_container("GH-500")
    seed_box("pipelines-dev-gh-500")
    volumes = %w[pipelines-dev-gh-500-bundle-amd64 pipelines-dev-gh-500-node-modules-amd64 pipelines-dev-gh-500-home]
    sibling = register_issue_worktree("GH-501", sandbox_worktree_path("gh-501"))
    seed_box("pipelines-dev-gh-501")

    stdout, stderr, status = run_helper("remove_worktree", "GH-500",
                                        box_environment("STUB_PODMAN_VOLUMES" => (volumes + %w[pipelines-dev-gh-501-home]).join(",")))

    assert status.success?, stderr
    refute box_exists?("pipelines-dev-gh-500")
    assert_equal volumes.sort, podman_calls.grep(/\Avolume rm /).map { _1.split.last }.sort
    refute_path_exists clone
    assert_equal 0, registry_count("worktrees", "GH-500")
    assert_equal 0, registry_count("sandbox_containers", "GH-500")
    assert_empty podman_calls.grep(/\Aimage rm /), "wt-remove keeps images"
    assert box_exists?("pipelines-dev-gh-501")
    assert_path_exists sibling
    assert_includes stdout, "Removed sandbox worktree GH-500"
  end

  def test_also_removes_a_legacy_profile_box_of_the_worktree
    register_issue_worktree("GH-502", sandbox_worktree_path("gh-502"))
    register_container("GH-502", "claude-matt")
    seed_box("pipelines-claude-matt-gh-502", "exited")

    _, stderr, status = run_helper("remove_worktree", "502", box_environment)

    assert status.success?, stderr
    refute box_exists?("pipelines-claude-matt-gh-502")
    assert_equal 0, registry_count("sandbox_containers", "GH-502")
  end

  def test_refuses_unpushed_commits_without_force_and_removes_nothing
    clone = register_issue_worktree("GH-503", sandbox_worktree_path("gh-503"), branch: "chore/GH-503", remote: :pushed, ahead: true)
    seed_box("pipelines-dev-gh-503")

    _, stderr, status = run_helper("remove_worktree", "GH-503", box_environment)

    refute status.success?
    assert_match(/unpushed.*--force/i, stderr)
    assert_path_exists clone
    assert box_exists?("pipelines-dev-gh-503")
    assert_empty podman_calls.grep(/\A(?:container )?rm /)
  end

  def test_force_removes_unpushed_work_with_a_warning
    clone = register_issue_worktree("GH-504", sandbox_worktree_path("gh-504"), branch: "chore/GH-504", remote: :pushed, ahead: true)

    stdout, stderr, status = run_helper("remove_worktree", "GH-504", "--force", box_environment)

    assert status.success?, stderr
    refute_path_exists clone
    assert_match(/unpushed.*chore\/GH-504/i, stdout)
  end

  # A scratch branch is never pushed; one still at origin/main holds no work, and nothing claims it is on GitHub.
  def test_a_scratch_branch_without_commits_of_its_own_is_not_unpushed_work
    identifier = "scratch-20261229120000-1"
    clone = make_clone(sandbox_worktree_path(identifier), branch: "chore/#{identifier}")
    git(clone, "update-ref", "refs/remotes/origin/main", "HEAD")
    run_helper("register_worktree", identifier, clone)

    stdout, stderr, status = run_helper("remove_worktree", identifier, box_environment)

    assert status.success?, stderr
    refute_path_exists clone
    refute_match(/unpushed/i, stdout)
    refute_includes stdout, "lives on GitHub"
  end

  def test_an_unknown_worktree_is_an_error
    _, stderr, status = run_helper("remove_worktree", "GH-599", box_environment)

    refute status.success?
    assert_includes stderr, "No sandbox worktree is registered for GH-599"
  end

  # `podman ps` lists box names and wt-init prints the scratch timestamp; both name the worktree too.
  def test_a_worktree_can_be_named_by_its_box_its_clone_folder_or_its_bare_scratch_timestamp
    names = {
      "scratch-20261230101827-1" => "pipelines-dev-scratch-20261230101827-1",
      "scratch-20261230101827-2" => "20261230101827-2",
      "scratch-20261230101827-3" => "scratch-20261230101827-3"
    }
    names.each_key { register_scratch_worktree(_1) }
    issue_clone = register_issue_worktree("GH-505", sandbox_worktree_path("gh-505-telemetry-dashboard"))
    register_container("GH-505", "claude-matt")
    seed_box("pipelines-claude-matt-gh-505-telemetry-dashboard")
    names = names.merge("GH-505" => "gh-505-telemetry-dashboard")

    names.each do |identifier, name|
      _, stderr, status = run_helper("remove_worktree", name, box_environment)

      assert status.success?, "#{name}: #{stderr}"
      assert_equal 0, registry_count("worktrees", identifier), name
    end
    refute_path_exists issue_clone
    refute box_exists?("pipelines-claude-matt-gh-505-telemetry-dashboard")
  end

  def test_a_legacy_profile_box_name_names_its_worktree
    clone = register_issue_worktree("GH-506", sandbox_worktree_path("gh-506"))
    register_container("GH-506", "claude-matt")

    _, stderr, status = run_helper("remove_worktree", "pipelines-claude-matt-gh-506", box_environment)

    assert status.success?, stderr
    refute_path_exists clone
  end

  # The agent home is removed with the box; --keep-sessions saves every agent's transcripts first.
  def test_keep_sessions_saves_every_agents_transcripts_from_every_box_before_removing_it
    clone = register_issue_worktree("GH-507", sandbox_worktree_path("gh-507"))
    register_container("GH-507", "claude-matt")
    seed_box("pipelines-dev-gh-507")
    seed_box("pipelines-claude-matt-gh-507", "exited")
    project = "-Users-me-pipelines--sandbox-worktrees-gh-507"
    subagent = "#{project}/#{"a" * 36}/subagents/agent-#{"b" * 120}.meta.json"
    seed_home_file("pipelines-dev-gh-507", "/root/.claude/projects/#{project}/one.jsonl", "claude\n")
    seed_home_file("pipelines-dev-gh-507", "/root/.claude/projects/#{subagent}", "subagent\n")
    seed_home_file("pipelines-dev-gh-507", "/root/.pi/agent/sessions/--Users-me-gh-507--/two.jsonl", "pi\n")
    seed_home_file("pipelines-claude-matt-gh-507", "/root/.claude/projects/#{project}/old.jsonl", "legacy\n")
    sessions = File.join(@temporary_directory, "sessions")

    stdout, stderr, status = run_helper("remove_worktree", "GH-507", "--keep-sessions",
                                        box_environment("SANDBOX_SESSIONS_DIR" => sessions))

    assert status.success?, stderr
    saved = Dir.glob(File.join(sessions, "GH-507", "*")).first
    assert saved, "nothing saved under #{sessions}: #{stdout}"
    assert_equal "claude\n", File.read(File.join(saved, "pipelines-dev-gh-507", "claude", project, "one.jsonl"))
    assert_equal "subagent\n", File.read(File.join(saved, "pipelines-dev-gh-507", "claude", subagent))
    assert_equal "pi\n", File.read(File.join(saved, "pipelines-dev-gh-507", "pi", "--Users-me-gh-507--", "two.jsonl"))
    assert_equal "legacy\n", File.read(File.join(saved, "pipelines-claude-matt-gh-507", "claude", project, "old.jsonl"))
    assert_includes stdout, "Saved 3 agent session files from pipelines-dev-gh-507 to #{File.join(saved, "pipelines-dev-gh-507")}"
    assert_operator podman_calls.index { _1.start_with?("cp ") }, :<, podman_calls.index { _1.match?(/\A(?:container )?rm /) }
    refute_path_exists clone
    refute box_exists?("pipelines-dev-gh-507")
  end

  # The agent wrote its home: a link out of it is not followed and is not recreated on the host.
  def test_keep_sessions_saves_only_regular_files
    register_issue_worktree("GH-508", sandbox_worktree_path("gh-508"))
    seed_box("pipelines-dev-gh-508")
    seed_home_file("pipelines-dev-gh-508", "/root/.claude/projects/p/real.jsonl")
    secret = File.join(@temporary_directory, "host-secret")
    File.write(secret, "secret\n")
    File.symlink(secret, File.join(@podman_state, "homes", "pipelines-dev-gh-508", "root/.claude/projects/p/link.jsonl"))
    sessions = File.join(@temporary_directory, "sessions")

    _, stderr, status = run_helper("remove_worktree", "GH-508", "--keep-sessions", box_environment("SANDBOX_SESSIONS_DIR" => sessions))

    assert status.success?, stderr
    files = Dir.glob(File.join(sessions, "**", "*"), File::FNM_DOTMATCH).reject { File.directory?(_1) }
    assert_equal %w[real.jsonl], files.map { File.basename(_1) }
    assert files.none? { File.symlink?(_1) }
  end

  def test_keep_sessions_with_an_agent_that_never_ran_saves_the_others
    register_issue_worktree("GH-509", sandbox_worktree_path("gh-509"))
    seed_box("pipelines-dev-gh-509")
    seed_home_file("pipelines-dev-gh-509", "/root/.pi/agent/sessions/--x--/only.jsonl")
    sessions = File.join(@temporary_directory, "sessions")

    stdout, stderr, status = run_helper("remove_worktree", "GH-509", "--keep-sessions", box_environment("SANDBOX_SESSIONS_DIR" => sessions))

    assert status.success?, stderr
    assert_includes stdout, "Saved 1 agent session file from pipelines-dev-gh-509"
    assert_equal 0, registry_count("worktrees", "GH-509")
  end

  # Without its box, `podman cp` cannot read the home volume; dropping the sessions is the user's call.
  def test_keep_sessions_refuses_a_home_volume_whose_box_is_gone_and_removes_nothing
    clone = register_issue_worktree("GH-510", sandbox_worktree_path("gh-510"))

    _, stderr, status = run_helper("remove_worktree", "GH-510", "--keep-sessions",
                                   box_environment("STUB_PODMAN_VOLUMES" => "pipelines-dev-gh-510-home",
                                                   "SANDBOX_SESSIONS_DIR" => File.join(@temporary_directory, "sessions")))

    refute status.success?
    assert_includes stderr, "pipelines-dev-gh-510-home"
    assert_includes stderr, "without --keep-sessions"
    assert_path_exists clone
    assert_empty podman_calls.grep(/\Avolume rm /)
  end

  def test_without_keep_sessions_nothing_is_copied_out
    register_issue_worktree("GH-511", sandbox_worktree_path("gh-511"))
    seed_box("pipelines-dev-gh-511")
    seed_home_file("pipelines-dev-gh-511", "/root/.claude/projects/p/one.jsonl")

    _, stderr, status = run_helper("remove_worktree", "GH-511", box_environment)

    assert status.success?, stderr
    assert_empty podman_calls.grep(/\Acp /)
  end

  def test_a_name_that_matches_no_worktree_lists_the_accepted_forms_and_the_registered_worktrees
    register_scratch_worktree("scratch-20261230101827-7")

    _, stderr, status = run_helper("remove_worktree", "pipelines-dev-nothing-here", box_environment)

    refute status.success?
    assert_includes stderr, "No sandbox worktree matches pipelines-dev-nothing-here"
    assert_match(/scratch name.*clone folder.*box name/, stderr)
    assert_includes stderr, "scratch-20261230101827-7"
  end
end

# wt-cleanup: lists what is stale, asks, removes, then drops agent images no container uses.
class DbHelperCleanupStaleTest < Minitest::Test
  include DbHelperTestSupport
  include DbHelperBoxSupport

  def test_dry_run_lists_every_kind_of_stale_worktree_and_orphan_and_removes_nothing
    stale_fixture

    stdout, stderr, status = run_helper("cleanup_stale", "--dry-run", box_environment(stale_environment))

    assert status.success?, stderr
    {
      "GH-510" => /closed/, "GH-511" => /merged/, "GH-512" => /finished/, "GH-513" => /clone.*(?:gone|missing)/,
      "scratch-20261229120000-2" => /stopped/, "scratch-20261229120000-3" => /no container|missing/
    }.each { |identifier, reason| assert_match(/#{identifier}.*#{reason.source}/i, stdout, identifier) }
    assert_match(/pipelines-dev-gh-999\b/, stdout, "orphan container")
    assert_match(/pipelines-dev-gone-home\b/, stdout, "orphan volume")
    assert_empty podman_calls.grep(/\A(?:container |volume |image )?rm /), "a dry run removes nothing"
    assert_path_exists sandbox_worktree_path("gh-510")
  end

  def test_keeps_open_issues_running_scratch_boxes_and_the_gateway
    stale_fixture

    stdout, = run_helper("cleanup_stale", "--dry-run", box_environment(stale_environment))

    refute_match(/GH-514|scratch-20261229120000-4|pipelines-sandbox-gateway|pipelines-dev-gh-514-home/, stdout)
  end

  def test_yes_removes_the_stale_worktrees_and_orphans_then_unused_images
    stale_fixture

    stdout, stderr, status = run_helper("cleanup_stale", "--yes", box_environment(stale_environment))

    assert status.success?, stderr
    %w[gh-510 gh-511 gh-512 scratch-20261229120000-2 scratch-20261229120000-3].each { refute_path_exists sandbox_worktree_path(_1) }
    %w[GH-510 GH-511 GH-512 GH-513 scratch-20261229120000-2 scratch-20261229120000-3].each { assert_equal 0, registry_count("worktrees", _1), _1 }
    refute box_exists?("pipelines-dev-gh-999")
    assert_includes podman_calls, "volume rm pipelines-dev-gone-home"
    assert_path_exists sandbox_worktree_path("gh-514")
    assert box_exists?("pipelines-dev-scratch-20261229120000-4")
    assert box_exists?("pipelines-sandbox-gateway")
    assert_includes stdout, "Removed unused sandbox image: localhost/pipelines-dev-agent-amd64:old"
  end

  def test_asks_before_removing_and_a_no_removes_nothing
    stale_fixture

    stdout, _, status = Open3.capture3(
      { "DB_HELPER_DATABASE_PATH" => @database_path, "DB_HELPER_REPO_ROOT" => @temporary_directory,
        "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}" }.merge(box_environment(stale_environment)),
      DB_HELPER, "cleanup_stale", stdin_data: "n\n"
    )

    assert status.success?
    assert_match(/\[y\/N\]/, stdout)
    assert_path_exists sandbox_worktree_path("gh-510")
    assert_empty podman_calls.grep(/\A(?:container |volume |image )?rm /)
  end

  def test_a_yes_answer_removes
    stale_fixture

    _, stderr, status = Open3.capture3(
      { "DB_HELPER_DATABASE_PATH" => @database_path, "DB_HELPER_REPO_ROOT" => @temporary_directory,
        "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}" }.merge(box_environment(stale_environment)),
      DB_HELPER, "cleanup_stale", stdin_data: "y\n"
    )

    assert status.success?, stderr
    refute_path_exists sandbox_worktree_path("gh-510")
  end

  # A folder the classifier refuses (here a linked worktree whose admin dir git pruned) is kept, and the list
  # says so before asking instead of promising a removal that is then skipped.
  def test_the_list_says_which_folders_it_will_keep
    folder = sandbox_worktree_path("gh-520")
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, ".git"), "gitdir: #{@temporary_directory}/.git/worktrees/gh-520\n")
    run_helper("register_worktree", "GH-520", folder, "--ticket=GH-520")

    stdout, stderr, status = run_helper("cleanup_stale", "--dry-run", box_environment("STUB_GH_ISSUES" => issues("520" => { "state" => "CLOSED" })))

    assert status.success?, stderr
    assert_match(/GH-520: issue #520 closed; .*folder kept/, stdout)
  end

  def test_nothing_stale_says_so
    stdout, stderr, status = run_helper("cleanup_stale", "--yes", box_environment)

    assert status.success?, stderr
    assert_includes stdout, "Nothing stale"
  end

  def test_wt_cleanup_runs_the_stale_cleanup_from_the_primary_checkout
    stale_fixture

    stdout, stderr, status = Open3.capture3(attach_environment.merge(box_environment(stale_environment)), toolkit("wt-cleanup"), "--dry-run")

    assert status.success?, stderr
    assert_match(/GH-510.*closed/, stdout)
    assert_path_exists sandbox_worktree_path("gh-510")
  end

  def test_wt_remove_removes_one_worktree_and_passes_force_through
    clone = register_issue_worktree("GH-505", sandbox_worktree_path("gh-505"), branch: "chore/GH-505", remote: :pushed, ahead: true)
    environment = attach_environment.merge(box_environment)

    _, refused, status = Open3.capture3(environment, toolkit("wt-remove"), "505")
    refute status.success?
    assert_match(/unpushed.*--force/i, refused)
    assert_path_exists clone

    _, stderr, status = Open3.capture3(environment, toolkit("wt-remove"), "505", "--force")
    assert status.success?, stderr
    refute_path_exists clone
  end

  def test_wt_remove_needs_exactly_one_worktree
    _, _, status = Open3.capture3(attach_environment, toolkit("wt-remove"))

    assert_equal 2, status.exitstatus
  end

  private

  def stale_fixture
    { "GH-510" => "gh-510", "GH-511" => "gh-511", "GH-512" => "gh-512", "GH-514" => "gh-514" }.each do |identifier, name|
      register_issue_worktree(identifier, sandbox_worktree_path(name))
    end
    register_container("GH-512", "claude-matt", "finished")
    seed_box("pipelines-claude-matt-gh-512", "exited")
    seed_box("pipelines-dev-gh-510")
    FileUtils.rm_rf(register_issue_worktree("GH-513", sandbox_worktree_path("gh-513"))) # registered, clone gone
    %w[2 3 4].each { register_scratch_worktree("scratch-20261229120000-#{_1}") }
    seed_box("pipelines-dev-scratch-20261229120000-2", "exited")
    seed_box("pipelines-dev-scratch-20261229120000-4", "running")
    seed_box("pipelines-dev-gh-999", "exited")
    seed_box("pipelines-sandbox-gateway")
  end

  def stale_environment
    {
      "STUB_GH_ISSUES" => issues("510" => { "state" => "CLOSED" }, "511" => { "state" => "MERGED" },
                                 "512" => { "state" => "OPEN" }, "513" => { "state" => "OPEN" }, "514" => { "state" => "OPEN" }),
      "STUB_PODMAN_VOLUMES" => %w[pipelines-dev-gone-home pipelines-dev-gone-bundle-amd64 pipelines-dev-gh-514-home].join(","),
      "STUB_PODMAN_IMAGES" => "localhost/pipelines-dev-agent-amd64:old"
    }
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

  def test_cleanup_finished_removes_the_dev_box_of_a_finished_worktree_and_its_volumes
    register_issue_worktree("GH-304", sandbox_worktree_path("gh-304"))
    register_container("GH-304")
    run_helper("update_container_status", "GH-304", "finished")
    container = "pipelines-dev-gh-304"
    volumes = %W[#{container}-bundle-amd64 #{container}-node-modules-amd64 #{container}-home]

    cleaned = cleanup_finished(nil, "STUB_PODMAN_LOG" => podman_log, "STUB_PODMAN_VOLUMES" => volumes.join(","))

    assert_includes cleaned, "Cleaned up GH-304 (dev)."
    assert_equal volumes.sort, podman_calls.grep(/\Avolume rm /).map { _1.split.last }.sort
    assert_includes podman_calls.join("\n"), container
    refute worktree_registered?("GH-304")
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

  # Uses chdir one level at a time because the final path exceeds PATH_MAX.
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

  def refusable_clones
    worktrees = File.dirname(sandbox_worktree_path("x"))
    @symlink_target = make_clone(File.join(@temporary_directory, "elsewhere", "real"))
    link = sandbox_worktree_path("gh-391")
    make_clone(link)
    finish("GH-391", link)
    FileUtils.rm_rf(link)
    File.symlink(@symlink_target, link)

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

  def cleanup_finished(_worktree_path = nil, environment = {})
    stdout, stderr, status = run_helper("cleanup_finished", { "STUB_TOOL_LOG" => tool_log }.merge(environment))
    assert status.success?, stderr
    stdout
  end

  def finish(identifier, path, profile: "claude-omcc")
    run_helper("register_worktree", identifier, path, "--ticket=#{identifier}")
    register_container(identifier, profile, "finished")
  end

  def worktree_registered?(identifier)
    run_helper("get_worktree", identifier).fetch(2).success?
  end
end

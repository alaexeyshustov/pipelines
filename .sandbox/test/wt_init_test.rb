require "minitest/autorun"
require "digest"
require "fileutils"
require "json"
require "open3"
require "shellwords"
require "sqlite3"
require "tmpdir"
require_relative "wt_fakes"

class WtInitTest < Minitest::Test
  SANDBOX = File.expand_path("..", __dir__)
  STUB_BIN = File.expand_path("support", __dir__)
  IDENTITY = %w[-c user.name=test -c user.email=test@example.com].freeze
  BRANCH = "fix/gh-42-fix-thing".freeze
  CONTAINER = "pipelines-dev-gh-42-fix-thing".freeze
  ISSUES = JSON.generate("42" => { "title" => "Fix thing", "labels" => [ "bug" ] }).freeze
  HOST_TOOLS = %w[git mise bundle zed].freeze

  def setup
    @root = File.realpath(Dir.mktmpdir("wt-init-test"))
    @origin = File.join(@root, "origin.git")
    @repo = File.join(@root, "repo")
    @home = File.join(@root, "home")
    @bin = File.join(@root, "bin")
    @tool_log = File.join(@root, "tools.log")
    @podman_log = File.join(@root, "podman.log")
    @podman_state = File.join(@root, "podman-state.json")
    @network_log = File.join(@root, "network.log")
    @image_built = File.join(@root, "image-built")
    FileUtils.mkdir_p(File.join(@home, ".claude-container"))
    File.write(File.join(@home, ".claude-container/oauth-token"), "token\n")
    build_repo
  end

  def teardown
    system("chmod", "-R", "u+rwx", @root, err: File::NULL)
    FileUtils.remove_entry(@root)
  end

  # ---- the clone (ADR 0003): unchanged behaviour under the new name ----

  def test_the_primarys_dev_database_is_not_copied_into_the_clone
    stdout, stderr, status = run_wt_init

    assert status.success?, "wt-init failed: #{stderr}"
    refute_path_exists File.join(worktree_path(stdout), "storage/development.sqlite3"), "the container seeds its own database"
  end

  def test_secret_files_stay_out_of_the_worktree
    stdout, stderr, status = run_wt_init

    assert status.success?, "wt-init failed: #{stderr}"
    worktree = worktree_path(stdout)

    %w[.env .env.local credentials.json token.yaml].each do |secret|
      refute File.exist?(File.join(worktree, secret)), "#{secret} must not be copied into the worktree"
    end
  end

  def test_creates_a_standalone_clone_not_a_linked_worktree
    clone = create_clone

    assert File.directory?(File.join(clone, ".git")), "the clone needs its own .git directory"
    refute_path_exists File.join(clone, ".git/objects/info/alternates"), "the clone must not borrow the primary's objects"
    assert_equal [ @repo ], git(@repo, "worktree", "list", "--porcelain").scan(/^worktree (.+)$/).flatten,
                 "the primary must have no linked worktree"
  end

  def test_clone_origin_is_the_primarys_remote_and_primary_gets_no_new_branch
    refs_before = git(@repo, "for-each-ref")

    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)

    assert_equal @origin, clone_config(clone, "remote.origin.url")
    assert_equal BRANCH, checked_out_branch(clone)
    assert_equal refs_before, git(@repo, "for-each-ref"), "the primary must not gain a branch or ref"
  end

  def test_a_new_branch_starts_from_the_tip_of_origin_main_not_the_primarys_main
    publish_to_main("newer.txt" => "after the primary last fetched\n")

    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)

    assert_equal BRANCH, checked_out_branch(clone)
    assert_equal "after the primary last fetched\n", File.read(File.join(clone, "newer.txt"))
  end

  def test_an_existing_worktree_keeps_its_branch
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    File.write(File.join(clone, ".git/HEAD"), "ref: refs/heads/feat/my-own-branch\n")

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed on reuse: #{stderr}"
    assert_equal "feat/my-own-branch", checked_out_branch(clone), "an initiated worktree must not get a new branch"
  end

  def test_clone_has_no_tagopt_left
    clone = create_clone

    assert_nil clone_config(clone, "remote.origin.tagopt")
    assert_equal "+refs/heads/*:refs/remotes/origin/*", clone_config(clone, "remote.origin.fetch")
    assert_equal "true", clone_config(clone, "push.autosetupremote")
  end

  def test_existing_remote_branch_is_tracked
    publish_branch(BRANCH, "remote.txt" => "from github\n")

    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)

    assert_equal "from github\n", File.read(File.join(clone, "remote.txt"))
    assert_equal BRANCH, checked_out_branch(clone)
    assert_equal "origin", clone_config(clone, "branch.#{BRANCH}.remote")
    assert_equal "refs/heads/#{BRANCH}", clone_config(clone, "branch.#{BRANCH}.merge")
    refute_includes git(@repo, "branch", "--list", BRANCH), BRANCH, "the primary must not get the branch"
  end

  def test_warns_when_the_primarys_local_branch_is_ahead_of_the_remote
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    git(@repo, "fetch", "-q", "origin")
    git(@repo, "branch", BRANCH, "origin/#{BRANCH}")
    git(@repo, "switch", "-q", BRANCH)
    File.write(File.join(@repo, "unpushed.txt"), "local\n")
    git(@repo, "add", "unpushed.txt")
    git(@repo, "commit", "-q", "-m", "local only")
    git(@repo, "switch", "-q", "main")

    stdout, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    clone = worktree_path(stdout)
    assert_match(/#{Regexp.escape(BRANCH)}.*not in the clone|not in the clone.*#{Regexp.escape(BRANCH)}/i, stdout + stderr)
    refute_path_exists File.join(clone, "unpushed.txt")
    assert_equal "from github\n", File.read(File.join(clone, "remote.txt"))
  end

  def test_legacy_local_branch_is_seeded_from_the_primary_and_checked_out
    git(@repo, "switch", "-q", "-c", BRANCH)
    File.write(File.join(@repo, "legacy.txt"), "only in the primary\n")
    git(@repo, "add", "legacy.txt")
    git(@repo, "commit", "-q", "-m", "legacy work")
    git(@repo, "switch", "-q", "main")

    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)

    assert File.directory?(File.join(clone, ".git")), "the clone needs its own .git directory"
    assert_equal "only in the primary\n", File.read(File.join(clone, "legacy.txt"))
    assert_equal BRANCH, checked_out_branch(clone)
    assert_empty git(@root, "ls-remote", "--heads", @origin, BRANCH).strip, "seeding must not publish the branch"
  end

  def test_commit_and_push_from_the_clone_reach_origin
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    main_before = git(@origin, "rev-parse", "refs/heads/main").strip
    File.write(File.join(clone, "agent.txt"), "from the box\n")
    container_git(clone, "add", "agent.txt")
    container_git(clone, "commit", "-q", "-m", "agent work")

    container_git(clone, "push", "-q")

    assert_equal main_before, git(@origin, "rev-parse", "refs/heads/main").strip, "a plain push from the clone updated main"
    assert_equal container_git(clone, "rev-parse", "HEAD").strip,
                 git(@root, "ls-remote", @origin, "refs/heads/#{BRANCH}").split.first,
                 "a plain push from the clone did not create origin/#{BRANCH}"
    assert_equal "Primary User <primary@example.com>",
                 container_git(clone, "log", "-1", "--format=%an <%ae>").strip
  end

  def test_clone_copies_only_the_commit_identity_from_the_primary
    clone = create_clone

    assert_equal "Primary User", clone_config(clone, "user.name")
    assert_equal "primary@example.com", clone_config(clone, "user.email")
    assert_nil clone_config(clone, "push.default"), "push.default must not be copied from the primary"
  end

  def test_new_branch_does_not_track_main
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)

    assert_equal BRANCH, checked_out_branch(clone)
    assert_nil clone_config(clone, "branch.#{BRANCH}.merge"), "a new branch must not track origin/main"
    assert_nil clone_config(clone, "branch.#{BRANCH}.remote")
  end

  def test_hooks_and_config_planted_in_the_clone_leave_the_primary_untouched
    clone = create_clone
    before = primary_checksums
    markers = File.join(@root, "markers")
    FileUtils.mkdir_p(markers)

    plant_in_clone(clone, markers)
    git(@repo, "status")
    git(@repo, "commit", "-q", "--allow-empty", "-m", "probe")
    _, alias_status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", *IDENTITY, "ci", chdir: @repo)

    assert_equal before, primary_checksums, "the primary's .git/config and hooks changed"
    assert_empty Dir.children(markers), "something planted in the clone ran in the primary: #{Dir.children(markers)}"
    refute alias_status.success?, "an alias planted in the clone reached the primary"
  end

  def test_reuse_runs_no_host_tool_in_the_clone_and_writes_nothing_into_it
    assert_reuse_leaves_the_clone_alone
  end

  def test_reuse_with_zed_runs_no_host_tool_in_the_clone_and_writes_nothing_into_it
    assert_reuse_leaves_the_clone_alone("--zed")
  end

  def test_the_zed_flag_is_passed_to_wt_attach_and_wt_init_writes_no_zed_files
    stdout, stderr, status = run_wt_init("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    clone = worktree_path(stdout)
    assert_equal [ [ "wt-attach", @repo, "GH-42 --zed" ] ], attach_calls
    refute_path_exists File.join(clone, ".zed")
    refute_includes File.read(File.join(clone, ".git/info/exclude")), ".zed", "the git exclude is gone; /.zed/ is tracked in .gitignore"
    assert_empty host_tool_calls.select { |tool, _, _| tool == "zed" }, "wt-attach opens Zed, not wt-init"
  end

  def test_wt_init_does_not_need_zed_installed_itself
    stdout, stderr, status = run_wt_init("--zed", "42", "STUB_GH_ISSUES" => ISSUES, "PATH" => path_without_zed)

    assert status.success?, "wt-init needed zed: #{stderr}"
    assert_equal [ [ "wt-attach", @repo, "GH-42 --zed" ] ], attach_calls, stdout
  end

  def test_mise_never_runs
    create_clone("--zed")

    assert_empty host_tool_calls.select { |tool, _, _| tool == "mise" }, "the Ruby version is the image's, not mise's"
  end

  def test_an_unknown_option_is_refused_before_anything_runs
    _, stderr, status = run_wt_init("--zedd", "42", "STUB_GH_ISSUES" => ISSUES)

    assert_equal 2, status.exitstatus
    assert_match(/Usage/, stderr)
    assert_empty tool_calls
  end

  def test_profiles_are_gone
    [ [ "--profile=pi" ], [ "--codex" ] ].each do |flags|
      _, stderr, status = run_wt_init(*flags, "42", "STUB_GH_ISSUES" => ISSUES)

      assert_equal 2, status.exitstatus, flags.inspect
      assert_match(/Usage/, stderr)
      assert_empty tool_calls
    end
  end

  def test_primary_is_resolved_from_the_script_not_the_working_directory
    stdout, stderr, status = run_wt_init(chdir: @root)

    assert status.success?, "wt-init failed outside the primary: #{stderr}"
    assert_equal File.join(@repo, ".sandbox/worktrees"), File.dirname(worktree_path(stdout))
  end

  # The ahead check needs the remote tip in the primary. When it is missing the
  # primary can't compare, and must say so rather than claim commits are lost.
  def test_says_it_could_not_compare_when_the_primary_lacks_the_remote_tip
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    git(@repo, "branch", BRANCH)

    stdout, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_match(/could not compare/i, stdout + stderr)
    refute_match(/not in the clone/, stdout + stderr, "an unknown comparison must not claim commits are missing")
  end

  def test_asks_the_remote_for_the_exact_branch_ref
    run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    lookups = tool_calls.select { |tool, _, arguments| tool == "git" && arguments.include?("ls-remote") }
    refute_empty lookups
    lookups.each do |_, _, arguments|
      assert_includes arguments, "refs/heads/#{BRANCH}"
      refute_includes arguments, "--heads", "--heads origin <branch> matches by suffix"
    end
  end

  # An existing branch carries agent-authored files, so symlinks in it must not
  # redirect host writes out of the clone.
  def test_symlinks_in_an_existing_remote_branch_do_not_redirect_host_writes
    zed_target, storage_target = outside_targets
    publish_branch(BRANCH, ".zed" => { link: zed_target }, "storage" => { link: storage_target })

    _, stderr, status = run_wt_init("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_nothing_written_outside(zed_target, storage_target)
  end

  def test_symlinks_in_a_legacy_local_branch_do_not_redirect_host_writes
    zed_target, storage_target = outside_targets
    publish_branch(BRANCH, ".zed" => { link: zed_target }, "storage" => { link: storage_target })
    git(@repo, "fetch", "-q", "origin", "#{BRANCH}:#{BRANCH}")
    git(@origin, "branch", "-q", "-D", BRANCH)

    _, stderr, status = run_wt_init("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_nothing_written_outside(zed_target, storage_target)
  end

  def test_a_dangling_symlink_is_not_created_through
    missing = File.join(@root, "nonexistent", "dir")
    publish_branch(BRANCH, "storage" => { link: missing })

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    refute_path_exists File.join(@root, "nonexistent"), "the host created a directory through a dangling symlink"
  end

  def test_a_file_named_zed_in_the_branch_is_left_alone
    publish_branch(BRANCH, ".zed" => "not a directory\n")

    stdout, stderr, status = run_wt_init("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init aborted: #{stderr}"
    assert_equal "not a directory\n", File.read(File.join(worktree_path(stdout), ".zed"))
    assert registered?("GH-42"), "the clone must stay registered"
  end

  # A destination appearing after this run's existence check belongs to another
  # run, so a failed clone must not delete it.
  def test_a_failed_clone_leaves_a_directory_another_run_created
    path = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")

    _, _, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "STUB_GIT_CLONE_COLLIDES" => "1")

    refute status.success?, "git clone into a non-empty directory must fail"
    assert_path_exists File.join(path, "marker"), "wt-init deleted a directory it did not create"
  end

  def test_a_failed_registration_removes_the_clone_and_the_retry_works
    worktrees = File.join(@repo, ".sandbox/worktrees")

    _, _, status = run_wt_init("DB_HELPER_DATABASE_PATH" => @root)

    refute status.success?, "registration against an unusable database must fail wt-init"
    assert_empty Dir.glob(File.join(worktrees, "*")), "an unregistered clone was left behind"
    stdout, stderr, retry_status = run_wt_init
    assert retry_status.success?, "the retry failed: #{stderr}"
    assert File.directory?(File.join(worktree_path(stdout), ".git"))
  end

  def test_a_clone_that_fails_partway_is_removed_so_the_retry_works
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    clone = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "STUB_GIT_FAIL" => "fetch origin #{Regexp.escape(BRANCH)}")

    refute status.success?, "the stubbed fetch should have failed wt-init"
    refute_path_exists clone, "the half-made clone was left behind: #{stderr}"
    retry_stdout, retry_stderr, retry_status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)
    assert retry_status.success?, "the retry failed: #{retry_stderr}"
    assert_equal clone, worktree_path(retry_stdout)
  end

  def test_no_warning_when_the_primarys_branch_is_not_ahead
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    git(@repo, "fetch", "-q", "origin")
    git(@repo, "branch", BRANCH, "origin/#{BRANCH}")

    stdout, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    refute_match(/not in the clone/, stdout + stderr)
  end

  def test_an_existing_path_the_registry_does_not_know_is_refused_untouched
    path = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")
    FileUtils.mkdir_p(path)
    File.write(File.join(path, "planted"), "x")

    [ [], [ "--zed" ] ].each do |options|
      _, _, status = run_wt_init(*options, "42", "STUB_GH_ISSUES" => ISSUES)

      refute status.success?, "wt-init #{options.join} must not adopt an unregistered path"
      assert_equal 1, status.exitstatus, "refused, not missing"
      assert_equal %w[planted], Dir.children(path)
      refute_path_exists File.join(path, ".git")
      assert_empty attach_calls, "a refused path must not be attached"
      assert_empty podman_rows.grep(/\Arun /), "a refused path must not get a container"
    end
  end

  # The path exists and the registry says it belongs to another identifier: it is never adopted for this one.
  def test_an_existing_path_registered_for_another_identifier_is_refused
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    helper = File.join(@repo, ".sandbox/bin/db_helper")
    scratch = "scratch-20260101000000-1"
    [ [ "register_worktree", "--remove", clone ], [ "register_worktree", scratch, clone ] ].each do |arguments|
      _, stderr, registered = Open3.capture3(db_environment, helper, *arguments)
      assert registered.success?, stderr
    end
    before = tree_checksums(clone)
    FileUtils.rm_f(@tool_log)

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    refute status.success?
    assert_equal 1, status.exitstatus
    assert_includes stderr, clone
    assert_includes stderr, scratch, "the refusal names who the path is registered for"
    assert_equal before, tree_checksums(clone), "a refused path is left untouched"
    assert_empty attach_calls, "a refused path must not be attached"
    assert_empty podman_rows.grep(/\Arun /), "a refused path must not get a container"
  end

  def test_a_copy_inside_a_clone_refuses_to_run
    clone = File.join(@repo, ".sandbox/worktrees/copy")
    git(@root, "init", "-q", "-b", "main", clone)
    FileUtils.mkdir_p(File.join(clone, ".sandbox"))
    FileUtils.cp_r(File.join(@repo, ".sandbox/bin"), File.join(clone, ".sandbox/bin"))

    _, stderr, status = Open3.capture3({ "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}", "STUB_TOOL_LOG" => @tool_log },
                                       File.join(clone, ".sandbox/bin/wt-init"), chdir: clone)

    refute status.success?
    assert_includes stderr, "primary checkout"
    assert_empty tool_calls
  end

  def test_the_identifier_may_be_a_registered_scratch_name
    first = create_clone
    scratch = File.basename(first)
    refs = Dir.children(File.join(@repo, ".sandbox/worktrees"))

    stdout, stderr, status = run_wt_init(scratch)

    assert status.success?, "the scratch restart failed: #{stderr}"
    assert_equal first, worktree_path(stdout)
    assert_equal refs, Dir.children(File.join(@repo, ".sandbox/worktrees")), "no second clone"
    assert_equal scratch, attach_calls.last.last, "the restart attaches to the scratch worktree"
  end

  # ---- the container: one long-lived box per worktree ----

  def test_help_names_the_flags
    stdout, stderr, status = run_wt_init("--help")

    assert status.success?, stderr
    %w[--claude --pi --zed --no-attach wt-attach].each { assert_includes stdout, _1 }
    refute_includes stdout, "--codex"
    assert_empty podman_rows
  end

  def test_a_missing_container_is_created_set_up_and_then_attached_in_that_order
    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_IMAGE_MISSING" => "1")

    assert status.success?, "wt-init failed: #{stderr}"
    rows = tool_calls.map { |tool, _, arguments| "#{tool} #{arguments}" }
    steps = [ /\Asandbox-network load-credentials/, /inspect/, /\Asandbox-image build/, /\Apodman run /,
              /\Apodman exec .*sandbox-setup/, /\Awt-attach GH-42/ ]
    indexes = steps.map { |step| rows.index { _1.match?(step) } || flunk("never ran #{step}: #{rows}") }
    assert_equal indexes.sort, indexes, "wrong order: #{rows}"
    assert_equal "load-credentials", network_calls.first
  end

  def test_the_container_is_created_detached_with_one_box_per_worktree
    stdout, stderr, status = run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    clone = worktree_path(stdout)
    run = podman_run
    argv = run.fetch("argv")
    before_boundary = argv.take_while { _1 != "--" }
    assert_equal CONTAINER, argv[argv.index("--name") + 1]
    assert_includes before_boundary, "--detach"
    assert_includes before_boundary, "--init"
    refute_includes before_boundary, "--interactive"
    refute_includes before_boundary, "--tty"
    assert_equal "4g", option(before_boundary, "--memory"), "the default memory is 4g"
    assert_equal "linux/amd64", option(before_boundary, "--platform")
    assert_equal clone, option(before_boundary, "--workdir")
    assert_match(/\Apipelines-dev-agent-amd64:\h+\z/, argv.last, "the image is the last word: the entrypoint is baked in")
    assert_equal "--", argv[-2]
    assert_match(/\A127\.0\.0\.1:(\d+):3000\z/, option(before_boundary, "--publish"))
    assert_includes env_values(before_boundary), "SANDBOX_WORKSPACE=#{clone}"
    assert_includes env_values(before_boundary), "SANDBOX_WORKTREE_NAME=#{File.basename(clone)}"
    assert_includes env_values(before_boundary), "BINDING=0.0.0.0"
    mounts = mount_values(before_boundary)
    assert_includes mounts, "type=bind,src=#{clone},dst=#{clone}"
    assert_includes mounts, "type=volume,src=#{CONTAINER}-bundle-amd64,dst=/bundle"
    assert_includes mounts, "type=volume,src=#{CONTAINER}-node-modules-amd64,dst=#{clone}/node_modules"
    assert_includes mounts, "type=volume,src=#{CONTAINER}-home,dst=/root"
    assert(mounts.any? { _1.include?("dst=/run/host-claude/oauth-token,ro") }, mounts.inspect)
    refute(mounts.any? { _1.include?(@repo) && !_1.include?(clone) }, "nothing of the primary is mounted")
  end

  # The booted and ready markers, the locks and the server pidfile must not outlive a boot: on the container
  # layer a `podman start` would show the previous boot's ready marker until the entrypoint removed it.
  def test_the_per_boot_state_lives_on_a_tmpfs
    _, stderr, status = run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    before_boundary = podman_run.fetch("argv").take_while { _1 != "--" }
    assert_equal "/run/pipelines-sandbox", option(before_boundary, "--tmpfs")
  end

  def test_the_memory_default_can_be_overridden
    run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES, "SANDBOX_MEMORY" => "6g")

    assert_equal "6g", option(podman_run.fetch("argv"), "--memory")
  end

  def test_the_port_belongs_to_the_worktree_and_survives_recreation
    run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
    first = published_port
    set_container("exited")
    run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES, "FAKE_AGENT_FINGERPRINT" => "f" * 64)
    assert_equal 2, WtFakes.calls(@podman_log).count { _1.fetch("argv").first == "run" }, "the stale box was recreated"
    assert_equal first, published_port, "a recreated box keeps its port"

    create_clone("--no-attach")

    refute_equal first, published_port, "a second worktree gets its own port"
    assert_includes 3001..3099, published_port
  end

  def test_the_image_is_built_only_when_a_container_is_about_to_be_created
    run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
    assert_empty image_builds, "a present image is not rebuilt"

    FileUtils.rm_rf([ @podman_state, @tool_log ])
    run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES, "FAKE_IMAGE_MISSING" => "1")
    assert_equal 1, image_builds.size
    assert_equal "build", image_builds.first.split.first
  end

  def test_a_running_ready_container_is_attached_without_a_build_or_a_setup
    create_clone("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
    FileUtils.rm_f([ @tool_log, @network_log ])
    File.delete(@image_built) if File.exist?(@image_built)

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_IMAGE_MISSING" => "1")

    assert status.success?, "wt-init failed: #{stderr}"
    assert_empty image_builds, "the state is checked before any build"
    assert_empty podman_rows.grep(/\Arun |\Astart |\Astop |\Arm |sandbox-setup/)
    assert_equal [ [ "wt-attach", @repo, "GH-42" ] ], attach_calls
  end

  def test_a_running_container_that_is_not_ready_gets_the_setup_and_is_then_attached
    create_clone("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
    set_container("running", ready: false)
    FileUtils.rm_f(@tool_log)

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_equal 1, podman_rows.grep(/sandbox-setup/).size
    assert_empty podman_rows.grep(/\Arun |\Astart |\Arm /)
    assert_equal [ [ "wt-attach", @repo, "GH-42" ] ], attach_calls
    assert_ready
  end

  def test_a_stopped_container_with_a_current_launch_config_is_started_and_set_up
    %w[exited created stopped configured].each do |state|
      FileUtils.rm_f(@podman_state)
      run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
      FileUtils.rm_f([ @tool_log, @network_log, @image_built ])
      set_container(state)

      _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_IMAGE_MISSING" => "1")

      assert status.success?, "#{state}: #{stderr}"
      assert_equal "load-credentials", network_calls.first, state
      assert_equal 1, podman_rows.grep(/\Astart /).size, state
      assert_empty podman_rows.grep(/\Arun |\Arm /), "#{state}: the box is kept"
      assert_empty image_builds, "#{state}: a start needs no build"
      assert_equal 1, podman_rows.grep(/sandbox-setup/).size, state
      assert_equal [ [ "wt-attach", @repo, "GH-42" ] ], attach_calls, state
    end
  end

  def test_a_stopped_container_with_a_stale_launch_config_is_replaced
    create_clone("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
    set_container("exited")
    FileUtils.rm_f([ @tool_log, @network_log ])

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_AGENT_FINGERPRINT" => "a" * 64, "FAKE_IMAGE_MISSING" => "1")

    assert status.success?, "wt-init failed: #{stderr}"
    rows = podman_rows
    removal = rows.index { _1.match?(/\A(?:container )?rm\b.*#{CONTAINER}/) } || flunk("the stale box was not removed: #{rows}")
    creation = rows.index { _1.start_with?("run ") } || flunk("no new box: #{rows}")
    assert_operator removal, :<, creation
    assert_equal 1, image_builds.size, "creation builds a missing image"
    assert_equal [ [ "wt-attach", @repo, "GH-42" ] ], attach_calls
    refute_includes rows.join("\n"), "volume rm", "only the container is replaced, never the volumes"
  end

  def test_a_running_container_with_a_stale_launch_config_warns_and_is_never_replaced
    create_clone("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)
    FileUtils.rm_f(@tool_log)

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_AGENT_FINGERPRINT" => "b" * 64)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_includes stderr, "wt-recreate"
    assert_empty podman_rows.grep(/\Arun |\Astart |\Astop |\Arm /)
    assert_equal [ [ "wt-attach", @repo, "GH-42" ] ], attach_calls
  end

  def test_a_paused_or_stopping_container_is_a_failure
    create_clone("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    %w[paused stopping].each do |state|
      set_container(state)
      FileUtils.rm_f(@tool_log)

      _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

      refute status.success?, state
      assert_includes stderr, state
      assert_empty podman_rows.grep(/\Arun |\Astart |\Astop |\Arm |sandbox-setup/), state
      assert_empty attach_calls, state
    end
  end

  def test_the_session_flags_are_passed_through_to_wt_attach
    create_clone("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    [ "--claude", "--pi", "--zed" ].each do |flag|
      FileUtils.rm_f(@tool_log)

      _, stderr, status = run_wt_init(flag, "42", "STUB_GH_ISSUES" => ISSUES)

      assert status.success?, "#{flag}: #{stderr}"
      assert_equal [ [ "wt-attach", @repo, "GH-42 #{flag}" ] ], attach_calls, flag
    end
  end

  def test_the_wt_attach_exit_status_is_wt_inits
    _, _, status = run_wt_init("STUB_ATTACH_STATUS" => "7")

    assert_equal 7, status.exitstatus
  end

  def test_no_attach_stops_after_the_setup_and_names_the_attach_command
    stdout, stderr, status = run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_empty attach_calls
    assert_match(/wt-attach GH-42/, stdout)
    assert_ready
  end

  def test_no_attach_with_a_session_flag_is_refused_before_anything_runs
    %w[--claude --pi --zed].each do |flag|
      _, stderr, status = run_wt_init("--no-attach", flag, "42", "STUB_GH_ISSUES" => ISSUES)

      assert_equal 2, status.exitstatus, flag
      assert_match(/Usage/, stderr, flag)
      assert_empty tool_calls, flag
    end
  end

  def test_the_url_and_the_shared_login_are_printed_and_the_container_is_marked_active
    stdout, stderr, status = run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_includes stdout, "http://127.0.0.1:#{published_port}"
    assert_includes stdout, "dev@example.com"
    assert_equal "active\n", registry("get_container_status", "GH-42")
  end

  # Fail fast: the user needs to know what broke, where the log is and what to run again.
  def test_a_failed_setup_exits_with_the_step_the_log_and_the_retry_command_and_never_attaches
    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_SETUP_FAIL" => "db:prepare")

    refute status.success?
    assert_includes stderr, "db:prepare"
    assert_match(/log/i, stderr)
    assert_match(/wt-init (?:GH-42|42)\b/, stderr, "the retry command")
    assert_empty attach_calls
    refute_ready
    assert_equal "created\n", registry("get_container_status", "GH-42"), "a half-set-up box is not active"
  end

  def test_a_retry_after_a_failed_setup_reuses_the_container
    run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_SETUP_FAIL" => "pnpm run build")
    FileUtils.rm_f(@tool_log)

    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_empty podman_rows.grep(/\Arun |\Arm /)
    assert_equal 1, podman_rows.grep(/sandbox-setup/).size
    assert_equal [ [ "wt-attach", @repo, "GH-42" ] ], attach_calls
  end

  def test_a_failed_load_credentials_runs_nothing_else
    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "STUB_LOAD_STATUS" => "1")

    refute status.success?
    refute_includes stderr, "missing script"
    assert_equal [ "load-credentials" ], network_calls
    assert_empty podman_rows
    assert_empty image_builds
    assert_empty attach_calls
  end

  def test_a_failed_image_build_stops_before_any_container_exists
    _, stderr, status = run_wt_init("42", "STUB_GH_ISSUES" => ISSUES, "FAKE_IMAGE_MISSING" => "1", "FAKE_BUILD_STATUS" => "1")

    refute status.success?, stderr
    refute_includes stderr, "missing script"
    assert_includes tool_calls.map { |tool, _, arguments| "#{tool} #{arguments}" }.join("\n"), "sandbox-image build"
    assert_empty podman_rows.grep(/\Arun /)
    assert_empty attach_calls
  end

  def test_a_legacy_per_profile_box_on_the_same_clone_is_warned_about_and_left_alone
    legacy = "pipelines-claude-matt-gh-42-fix-thing"
    File.write(@podman_state, JSON.generate("containers" => { legacy => { "status" => "running", "labels" => {}, "ready" => false } }))

    _, stderr, status = run_wt_init("42", "--no-attach", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed: #{stderr}"
    assert_includes stderr, legacy
    assert_empty podman_rows.grep(/\A(?:container )?(?:stop|rm|kill)\b.*#{legacy}/), "legacy boxes remain as they are"
  end

  private

  def build_repo
    git(@root, "init", "--bare", "-b", "main", @origin)
    git(@root, "init", "-b", "main", @repo)
    git(@repo, "remote", "add", "origin", @origin)
    # Like the real primary: the identity and push.default=upstream live in
    # its local config.
    git(@repo, "config", "user.name", "Primary User")
    git(@repo, "config", "user.email", "primary@example.com")
    git(@repo, "config", "push.default", "upstream")

    FileUtils.mkdir_p(File.join(@repo, ".sandbox/bin"))
    %w[wt-init db_helper db_helper.rb].each do |file|
      WtFakes.copy_script(File.join(SANDBOX, "bin", file), File.join(@repo, ".sandbox/bin", file))
    end
    FileUtils.cp(File.join(STUB_BIN, "wt-attach"), File.join(@repo, ".sandbox/bin/wt-attach"))
    WtFakes.write_executable(File.join(@repo, ".sandbox/bin/sandbox-network"), WtFakes.sandbox_network_source)
    WtFakes.write_executable(File.join(@repo, ".sandbox/bin/sandbox-image"), WtFakes.sandbox_image_source)
    WtFakes.install_podman(@bin)
    File.write(File.join(@repo, "README.md"), "repo\n")
    git(@repo, "add", "-A")
    git(@repo, "commit", "-m", "init")
    git(@repo, "push", "origin", "main")

    File.write(File.join(@repo, ".worktreeinclude"), <<~LIST)
      .env
      .env.local
      credentials.json
      token.yaml
      storage/development.sqlite3
    LIST
    %w[.env .env.local credentials.json token.yaml].each { |name| File.write(File.join(@repo, name), "secret\n") }
    FileUtils.mkdir_p(File.join(@repo, "storage"))
    File.write(File.join(@repo, "storage/development.sqlite3"), "sqlite")
  end

  def run_wt_init(*arguments, **environment)
    chdir = environment.delete(:chdir) || @repo
    Open3.capture3(
      {
        "HOME" => @home,
        "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"),
        "DB_HELPER_REPO_ROOT" => @repo,
        "GIT_CONFIG_GLOBAL" => File.join(@root, "gitconfig"),
        "STUB_TOOL_LOG" => @tool_log,
        "FAKE_PODMAN_LOG" => @podman_log,
        "FAKE_PODMAN_STATE" => @podman_state,
        "FAKE_NETWORK_LOG" => @network_log,
        "FAKE_IMAGE_BUILT" => @image_built,
        "PATH" => "#{@bin}:#{STUB_BIN}:#{ENV.fetch("PATH")}"
      }.merge(environment),
      File.join(@repo, ".sandbox/bin/wt-init"),
      *arguments,
      chdir: chdir
    )
  end

  def assert_reuse_leaves_the_clone_alone(*options)
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    escape = File.join(@root, "escape")
    FileUtils.mkdir_p(escape)
    FileUtils.rm_rf(File.join(clone, "storage"))
    File.symlink(escape, File.join(clone, "storage"))
    before = tree_checksums(clone)
    File.write(@tool_log, "")

    _, stderr, status = run_wt_init(*options, "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "wt-init failed on reuse: #{stderr}"
    assert_empty host_tool_calls_in(clone), "git, mise, bundle or zed ran in or against the clone"
    assert_empty Dir.children(escape), "a planted symlink was followed on the host"
    assert_equal before, tree_checksums(clone), "reuse wrote into the clone"
  end

  def path_without_zed
    stubs = File.join(@root, "stubs-without-zed")
    FileUtils.mkdir_p(stubs)
    Dir.children(STUB_BIN).reject { _1 == "zed" }.each { File.symlink(File.join(STUB_BIN, _1), File.join(stubs, _1)) }
    system_dirs = ENV.fetch("PATH").split(File::PATH_SEPARATOR).reject { File.exist?(File.join(_1, "zed")) }
    [ @bin, stubs, *system_dirs ].join(File::PATH_SEPARATOR)
  end

  def outside_targets
    [ "zed", "storage" ].map { File.join(@root, "outside-#{_1}").tap { |dir| FileUtils.mkdir_p(dir) } }
  end

  def registered?(identifier)
    _, _, status = Open3.capture3(db_environment, File.join(@repo, ".sandbox/bin/db_helper"), "get_worktree", identifier)
    status.success?
  end

  def registry(*arguments)
    stdout, stderr, status = Open3.capture3(db_environment, File.join(@repo, ".sandbox/bin/db_helper"), *arguments)
    assert status.success?, stderr
    stdout
  end

  def db_environment
    { "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"), "DB_HELPER_REPO_ROOT" => @repo }
  end

  def assert_nothing_written_outside(*targets)
    targets.each { |target| assert_empty Dir.children(target), "the host wrote through a symlink into #{target}" }
  end

  def create_clone(*arguments, **environment)
    stdout, stderr, status = run_wt_init(*arguments, **environment)
    assert status.success?, "wt-init failed: #{stderr}"
    worktree_path(stdout)
  end

  def worktree_path(stdout)
    path = stdout[/^Sandbox worktree ready(?: for \S+)?: (.+)$/, 1]
    flunk "no worktree path in output: #{stdout}" unless path
    path
  end

  # Read from HEAD without running git in the clone.
  def checked_out_branch(clone)
    head = File.join(clone, ".git/HEAD")
    assert File.file?(head), "#{clone} is not a standalone clone: no .git/HEAD"
    File.read(head)[%r{ref: refs/heads/(.+)}, 1]
  end

  # Pushes from a separate checkout so neither the primary nor a clone sees the
  # branch before wt-init fetches.
  def publish_branch(branch, files)
    other = File.join(@root, "other")
    git(@root, "clone", "-q", @origin, other) unless File.directory?(other)
    git(other, "switch", "-q", "-c", branch, "origin/main")
    write_files(other, files)
    git(other, "add", "-A")
    git(other, "commit", "-q", "-m", "remote work")
    git(other, "push", "-q", "origin", branch)
  end

  def publish_to_main(files)
    other = File.join(@root, "other-main")
    git(@root, "clone", "-q", @origin, other) unless File.directory?(other)
    write_files(other, files)
    git(other, "add", "-A")
    git(other, "commit", "-q", "-m", "main moved on")
    git(other, "push", "-q", "origin", "main")
  end

  def write_files(directory, files)
    files.each do |name, contents|
      path = File.join(directory, name)
      contents.is_a?(Hash) ? File.symlink(contents.fetch(:link), path) : File.write(path, contents)
    end
  end

  # Reads .git/config via --file so git never runs inside the clone.
  def clone_config(clone, key)
    config = File.join(clone, ".git/config")
    assert File.file?(config), "#{clone} is not a standalone clone: no .git/config"
    output, status = Open3.capture2({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "config", "--file", config, "--get", key)
    status.success? ? output.strip : nil
  end

  def plant_in_clone(clone, markers)
    hooks = File.expand_path(git(clone, "rev-parse", "--git-path", "hooks").strip, clone)
    write_hook(hooks, "#{markers}/hook")
    hooks_path = File.join(@root, "elsewhere-hooks")
    write_hook(hooks_path, "#{markers}/hookspath")
    fsmonitor = File.join(@root, "fsmonitor")
    File.write(fsmonitor, "#!/bin/sh\ntouch #{markers}/fsmonitor\n")
    File.chmod(0o755, fsmonitor)

    git(clone, "config", "core.hooksPath", hooks_path)
    git(clone, "config", "core.fsmonitor", fsmonitor)
    git(clone, "config", "alias.ci", "!touch #{markers}/alias")
    git(clone, "config", "filter.x.clean", "touch #{markers}/filter")
  end

  def write_hook(directory, marker)
    FileUtils.mkdir_p(directory)
    path = File.join(directory, "pre-commit")
    File.write(path, "#!/bin/sh\ntouch #{marker}\n")
    File.chmod(0o755, path)
  end

  def primary_checksums
    files = [ File.join(@repo, ".git/config"), *Dir.glob(File.join(@repo, ".git/hooks/**/*")).select { File.file?(_1) } ]
    files.sort.to_h { [ _1, Digest::SHA256.file(_1).hexdigest ] }
  end

  def tree_checksums(directory)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: directory).reject { _1 == "." || _1.end_with?("/.") }.sort.to_h do |entry|
      path = File.join(directory, entry)
      digest = if File.symlink?(path) then File.readlink(path)
      elsif File.file?(path) then Digest::SHA256.file(path).hexdigest
      end
      [ entry, [ File.ftype(path), digest ] ]
    end
  end

  def attach_calls
    tool_calls.select { |tool, _, _| tool == "wt-attach" }
  end

  def tool_calls
    return [] unless File.exist?(@tool_log)

    File.readlines(@tool_log, chomp: true).map { _1.split("\t", 3) }
  end

  def host_tool_calls
    tool_calls.select { |tool, _, _| HOST_TOOLS.include?(tool) }
  end

  def host_tool_calls_in(directory)
    host_tool_calls.select do |_tool, cwd, arguments|
      words = Shellwords.split(arguments) rescue arguments.split
      effective = words.each_with_index.reduce(cwd) { |dir, (word, index)| word == "-C" ? File.expand_path(words.fetch(index + 1, "."), dir) : dir }
      effective == directory || effective.start_with?("#{directory}/") || words.any? { _1.include?(directory) }
    end
  end

  def podman_rows
    tool_calls.select { |tool, _, _| tool == "podman" }.map(&:last)
  end

  def image_builds
    tool_calls.select { |tool, _, arguments| tool == "sandbox-image" && arguments.start_with?("build") }.map(&:last)
  end

  def network_calls
    File.exist?(@network_log) ? File.readlines(@network_log, chomp: true).map { _1.split.first } : []
  end

  def podman_run
    WtFakes.calls(@podman_log).reverse.find { _1.fetch("argv").first == "run" } || flunk("no container was created")
  end

  def published_port
    publish = option(podman_run.fetch("argv"), "--publish")
    Integer(publish[/\A127\.0\.0\.1:(\d+):3000\z/, 1])
  end

  def option(argv, flag)
    argv[argv.index(flag) + 1]
  end

  def env_values(argv)
    argv.each_cons(2).select { |flag, _| flag == "--env" }.map(&:last)
  end

  def mount_values(argv)
    argv.each_cons(2).select { |flag, _| flag == "--mount" }.map(&:last)
  end

  def set_container(status, ready: nil)
    flunk "no container was created" unless File.exist?(@podman_state)
    state = JSON.parse(File.read(@podman_state))
    box = state.fetch("containers").fetch(CONTAINER)
    box["status"] = status
    box["ready"] = ready unless ready.nil?
    File.write(@podman_state, JSON.generate(state))
  end

  def ready?
    JSON.parse(File.read(@podman_state)).dig("containers", CONTAINER, "ready")
  end

  def assert_ready = assert(ready?, "the ready marker is not set")
  def refute_ready = refute(ready?, "the ready marker must stay unset")

  def git(directory, *arguments)
    output, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", *IDENTITY, *arguments, chdir: directory)
    raise "git #{arguments.join(" ")} failed: #{output}" unless status.success?

    output
  end

  # Git as the container runs it: no system config, a global config that
  # refuses to guess an identity (the box's root@<hostname> has no usable
  # email), and no identity from the environment.
  def container_git(directory, *arguments)
    global = File.join(@root, "container-gitconfig")
    File.write(global, "[user]\n\tuseConfigOnly = true\n") unless File.exist?(global)
    environment = {
      "GIT_CONFIG_GLOBAL" => global, "GIT_CONFIG_NOSYSTEM" => "1", "EMAIL" => nil,
      "GIT_AUTHOR_NAME" => nil, "GIT_AUTHOR_EMAIL" => nil, "GIT_COMMITTER_NAME" => nil, "GIT_COMMITTER_EMAIL" => nil
    }
    output, status = Open3.capture2e(environment, "git", *arguments, chdir: directory)
    raise "container git #{arguments.join(" ")} failed: #{output}" unless status.success?

    output
  end
end

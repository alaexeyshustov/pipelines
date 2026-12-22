require "minitest/autorun"
require "digest"
require "fileutils"
require "json"
require "open3"
require "shellwords"
require "sqlite3"
require "tmpdir"

# init-worktree creates one standalone clone per sandbox (GH #340): its own
# .git and the GitHub remote, never a linked worktree of the primary, and the
# host runs nothing inside the clone once it exists. The tests play the host
# (and, where they say so, the container) on real temporary repositories.
class InitWorktreeTest < Minitest::Test
  SANDBOX = File.expand_path("..", __dir__)
  STUB_BIN = File.expand_path("support", __dir__)
  IDENTITY = %w[-c user.name=test -c user.email=test@example.com].freeze
  BRANCH = "fix/gh-42-fix-thing".freeze
  ISSUES = JSON.generate("42" => { "title" => "Fix thing", "labels" => [ "bug" ] }).freeze

  def setup
    @root = File.realpath(Dir.mktmpdir("init-worktree-test"))
    @origin = File.join(@root, "origin.git")
    @repo = File.join(@root, "repo")
    @home = File.join(@root, "home")
    @tool_log = File.join(@root, "tools.log")
    FileUtils.mkdir_p(@home)
    build_repo
  end

  def teardown
    system("chmod", "-R", "u+rwx", @root, err: File::NULL)
    FileUtils.remove_entry(@root)
  end

  def test_scratch_worktree_receives_only_the_database_from_the_include_list
    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
    worktree = worktree_path(stdout)

    assert File.file?(File.join(worktree, "storage/development.sqlite3")), "database was not copied"
    assert_equal [ [ 1, "keep me" ] ], database_rows(File.join(worktree, "storage/development.sqlite3"), "SELECT id, body FROM notes")
  end

  def test_secret_files_stay_out_of_the_worktree
    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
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

    stdout, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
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

  # Plays the container: no global identity and a plain `git push`, so the
  # test exercises only what the clone itself carries. The commit needs the
  # identity copied from the primary (B1), and the push must create the
  # issue branch on origin, never update main (B2).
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

  def test_zed_exclude_is_written_to_the_clone_not_the_primary
    clone = create_clone("--zed")

    exclude = File.join(clone, ".git/info/exclude")
    assert File.file?(exclude), "the clone has its own .git/info/exclude"
    assert_includes File.readlines(exclude, chomp: true), ".zed/"
    refute_includes File.read(File.join(@repo, ".git/info/exclude")), ".zed/"
  end

  def test_reuse_runs_nothing_in_the_clone_and_writes_nothing_into_it
    assert_reuse_leaves_the_clone_alone
  end

  # With --zed the Zed setup and window are still only for a fresh clone, and
  # starting the agent stays with the user.
  def test_reuse_with_zed_runs_nothing_in_the_clone_and_writes_nothing_into_it
    assert_reuse_leaves_the_clone_alone("--zed")

    assert_empty tool_calls.select { |tool, _, _| %w[zed mise].include?(tool) }, "zed or mise ran on reuse"
    assert_empty attach_calls, "--zed must leave starting the agent to the user"
  end

  def test_with_zed_opens_zed_and_prints_attach_from_the_primary
    stdout, stderr, status = run_init_worktree("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
    clone = worktree_path(stdout)
    assert_includes tool_calls, [ "zed", @repo, "-n #{clone}" ]
    assert_includes stdout, "cd #{@repo} && #{@repo}/.sandbox/bin/attach-worktree GH-42"
    refute_includes stdout, "cd #{clone} &&"
    assert_empty attach_calls, "--zed must leave starting the agent to the user"
  end

  def test_zed_option_is_accepted_after_the_issue
    stdout, stderr, status = run_init_worktree("42", "--zed", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_includes tool_calls, [ "zed", @repo, "-n #{worktree_path(stdout)}" ]
    assert_empty attach_calls
  end

  def test_without_zed_attaches_from_the_primary_and_leaves_zed_alone
    stdout, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
    clone = worktree_path(stdout)
    assert_equal [ [ "attach-worktree", @repo, "GH-42" ] ], attach_calls
    assert_empty tool_calls.select { |tool, _, _| %w[zed mise].include?(tool) }, "zed or mise ran without --zed"
    refute_path_exists File.join(clone, ".zed")
    assert_equal [ [ 1, "keep me" ] ], database_rows(File.join(clone, "storage/development.sqlite3"), "SELECT id, body FROM notes"),
                 "the dev database is still installed"
  end

  def test_without_zed_a_scratch_clone_is_attached_by_its_name
    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_equal [ [ "attach-worktree", @repo, File.basename(worktree_path(stdout)) ] ], attach_calls
  end

  def test_without_zed_an_existing_clone_is_attached
    create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    File.write(@tool_log, "")

    _, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed on reuse: #{stderr}"
    assert_equal [ [ "attach-worktree", @repo, "GH-42" ] ], attach_calls
  end

  def test_the_attach_exit_status_is_init_worktrees
    _, _, status = run_init_worktree("STUB_ATTACH_STATUS" => "7")

    assert_equal 7, status.exitstatus
  end

  def test_an_unknown_option_is_refused_before_anything_runs
    _, stderr, status = run_init_worktree("--zedd", "42", "STUB_GH_ISSUES" => ISSUES)

    assert_equal 2, status.exitstatus
    assert_match(/Usage/, stderr)
    assert_empty tool_calls
  end

  def test_primary_is_resolved_from_the_script_not_the_working_directory
    stdout, stderr, status = run_init_worktree(chdir: @root)

    assert status.success?, "init-worktree failed outside the primary: #{stderr}"
    assert_equal File.join(@repo, ".sandbox/worktrees"), File.dirname(worktree_path(stdout))
  end

  # The ahead check needs the remote tip in the primary. When it is missing the
  # primary can't compare, and must say so rather than claim commits are lost.
  def test_says_it_could_not_compare_when_the_primary_lacks_the_remote_tip
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    git(@repo, "branch", BRANCH)

    stdout, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_match(/could not compare/i, stdout + stderr)
    refute_match(/not in the clone/, stdout + stderr, "an unknown comparison must not claim commits are missing")
  end

  def test_asks_the_remote_for_the_exact_branch_ref
    run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    lookups = tool_calls.select { |tool, _, arguments| tool == "git" && arguments.include?("ls-remote") }
    refute_empty lookups
    lookups.each do |_, _, arguments|
      assert_includes arguments, "refs/heads/#{BRANCH}"
      refute_includes arguments, "--heads", "--heads origin <branch> matches by suffix"
    end
  end

  # Finding 1: a branch already on GitHub (or only in the primary) arrives with
  # agent-authored files, so the fresh clone is not trusted. Symlinks it
  # carries must not lead the host's writes out of the clone.
  def test_symlinks_in_an_existing_remote_branch_do_not_redirect_host_writes
    zed_target, storage_target = outside_targets
    publish_branch(BRANCH, ".zed" => { link: zed_target }, "storage" => { link: storage_target })

    stdout, stderr, status = run_init_worktree("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "a refused write is skipped with a warning, not a failure: #{stderr}"
    assert_nothing_written_outside(zed_target, storage_target)
    assert_match(/symlink|refus/i, stdout + stderr)
    assert_zed_skipped(worktree_path(stdout), stdout + stderr)
  end

  def test_symlinks_in_a_legacy_local_branch_do_not_redirect_host_writes
    zed_target, storage_target = outside_targets
    publish_branch(BRANCH, ".zed" => { link: zed_target }, "storage" => { link: storage_target })
    git(@repo, "fetch", "-q", "origin", "#{BRANCH}:#{BRANCH}")
    git(@origin, "branch", "-q", "-D", BRANCH)

    stdout, stderr, status = run_init_worktree("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "a refused write is skipped with a warning, not a failure: #{stderr}"
    assert_nothing_written_outside(zed_target, storage_target)
    assert_match(/symlink|refus/i, stdout + stderr)
    assert_zed_skipped(worktree_path(stdout), stdout + stderr)
  end

  def test_a_dangling_symlink_is_not_created_through
    missing = File.join(@root, "nonexistent", "dir")
    publish_branch(BRANCH, "storage" => { link: missing })

    stdout, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
    refute_path_exists File.join(@root, "nonexistent"), "the host created a directory through a dangling symlink"
    assert_match(/symlink/i, stdout + stderr)
  end

  # N3: a plain file where the host wants the .zed directory must not leave
  # init half-done after the clone is registered.
  def test_a_file_named_zed_in_the_branch_is_skipped_with_a_warning
    publish_branch(BRANCH, ".zed" => "not a directory\n")

    stdout, stderr, status = run_init_worktree("--zed", "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree aborted halfway: #{stderr}"
    clone = worktree_path(stdout)
    assert_match(/\.zed/, stderr, "a warning must mention .zed")
    assert_equal "not a directory\n", File.read(File.join(clone, ".zed"))
    assert_equal [ [ 1, "keep me" ] ], database_rows(File.join(clone, "storage/development.sqlite3"), "SELECT id, body FROM notes"),
                 "the dev database is still installed"
    assert_zed_skipped(clone, stdout + stderr)
    assert registered?("GH-42"), "the clone must stay registered"
  end

  # S1a: the destination appearing after this run's own existence check is
  # another run's, and a failed clone must not delete it.
  def test_a_failed_clone_leaves_a_directory_another_run_created
    path = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")

    _, _, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES, "STUB_GIT_CLONE_COLLIDES" => "1")

    refute status.success?, "git clone into a non-empty directory must fail"
    assert_path_exists File.join(path, "marker"), "init-worktree deleted a directory it did not create"
  end

  # S1b: registration is part of making the clone.
  def test_a_failed_registration_removes_the_clone_and_the_retry_works
    worktrees = File.join(@repo, ".sandbox/worktrees")

    _, _, status = run_init_worktree("DB_HELPER_DATABASE_PATH" => @root)

    refute status.success?, "registration against an unusable database must fail init-worktree"
    assert_empty Dir.glob(File.join(worktrees, "*")), "an unregistered clone was left behind"
    stdout, stderr, retry_status = run_init_worktree
    assert retry_status.success?, "the retry failed: #{stderr}"
    assert File.directory?(File.join(worktree_path(stdout), ".git"))
  end

  # The Ruby check reads the clone's mise config if it runs there; it has to
  # run against the primary.
  def test_mise_never_runs_in_a_fresh_clone
    clone = create_clone("--zed")

    mise_calls = tool_calls.select { |tool, _, _| tool == "mise" }
    refute_empty mise_calls, "the fixture should exercise configure_worktree_ruby"
    mise_in_clone = tool_calls_in(clone).select { |tool, _, _| tool == "mise" }
    assert_empty mise_in_clone, "mise ran in or against the fresh clone: #{mise_in_clone}"
  end

  # Finding M3: a clone that fails partway must not block the retry.
  def test_a_clone_that_fails_partway_is_removed_so_the_retry_works
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    clone = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")

    _, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES, "STUB_GIT_FAIL" => "fetch origin #{Regexp.escape(BRANCH)}")

    refute status.success?, "the stubbed fetch should have failed init-worktree"
    refute_path_exists clone, "the half-made clone was left behind: #{stderr}"
    retry_stdout, retry_stderr, retry_status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)
    assert retry_status.success?, "the retry failed: #{retry_stderr}"
    assert_equal clone, worktree_path(retry_stdout)
  end

  def test_no_warning_when_the_primarys_branch_is_not_ahead
    publish_branch(BRANCH, "remote.txt" => "from github\n")
    git(@repo, "fetch", "-q", "origin")
    git(@repo, "branch", BRANCH, "origin/#{BRANCH}")

    stdout, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed: #{stderr}"
    refute_match(/not in the clone/, stdout + stderr)
  end

  def test_an_existing_path_the_registry_does_not_know_is_refused_untouched
    path = File.join(@repo, ".sandbox/worktrees/gh-42-fix-thing")
    FileUtils.mkdir_p(path)
    File.write(File.join(path, "planted"), "x")

    [ [], [ "--zed" ] ].each do |options|
      stdout, _, status = run_init_worktree(*options, "42", "STUB_GH_ISSUES" => ISSUES)

      refute status.success?, "init-worktree #{options.join} must not adopt an unregistered path"
      assert_equal %w[planted], Dir.children(path)
      refute_path_exists File.join(path, ".git")
      assert_empty tool_calls.select { |tool, _, arguments| tool == "zed" && arguments.include?(path) }, stdout
      assert_empty attach_calls, "a refused path must not be attached"
    end
  end

  def test_without_zed_zed_need_not_be_installed
    stdout, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES, "PATH" => path_without_zed)

    assert status.success?, "init-worktree needed zed without --zed: #{stderr}"
    assert_equal [ [ "attach-worktree", @repo, "GH-42" ] ], attach_calls, stdout
  end

  def test_with_zed_zed_must_be_installed
    _, stderr, status = run_init_worktree("--zed", "42", "STUB_GH_ISSUES" => ISSUES, "PATH" => path_without_zed)

    refute status.success?
    assert_includes stderr, "Required command not found: zed"
    assert_empty tool_calls
  end

  def test_an_existing_path_registered_for_another_clone_is_refused
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    other = File.join(@repo, ".sandbox/worktrees/other")
    git(@root, "init", "-q", "-b", "main", other)
    _, stderr, registered = Open3.capture3(
      { "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"), "DB_HELPER_REPO_ROOT" => @repo },
      File.join(@repo, ".sandbox/bin/db_helper"), "register_worktree", "GH-42", other, "--ticket=GH-42"
    )
    assert registered.success?, stderr

    _, stderr, status = run_init_worktree("42", "STUB_GH_ISSUES" => ISSUES)

    refute status.success?
    assert_includes stderr, "expected #{clone}"
  end

  def test_a_copy_inside_a_clone_refuses_to_run
    clone = File.join(@repo, ".sandbox/worktrees/copy")
    git(@root, "init", "-q", "-b", "main", clone)
    FileUtils.mkdir_p(File.join(clone, ".sandbox"))
    FileUtils.cp_r(File.join(@repo, ".sandbox/bin"), File.join(clone, ".sandbox/bin"))

    _, stderr, status = Open3.capture3({ "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}", "STUB_TOOL_LOG" => @tool_log },
                                       File.join(clone, ".sandbox/bin/init-worktree"), chdir: clone)

    refute status.success?
    assert_includes stderr, "primary checkout"
    assert_empty tool_calls
  end

  # GH #268: RAILS_MASTER_KEY reaches agents, so a clone must never hold a decryptable Google token.
  def test_the_clones_copy_of_the_dev_database_is_scrubbed_and_the_source_keeps_its_row
    stdout, stderr, status = run_init_worktree
    assert status.success?, "init-worktree failed: #{stderr}"
    copy = File.join(worktree_path(stdout), "storage/development.sqlite3")

    assert_equal 0, database_rows(copy, "SELECT COUNT(*) FROM google_oauth_tokens").dig(0, 0)
    assert_no_marker File.binread(copy), "the clone's database"
    assert_equal [ [ "gmail", MARKER_B ] ],
                 database_rows(File.join(@repo, "storage/development.sqlite3"), "SELECT key, token FROM google_oauth_tokens")
    refute_path_exists "#{copy}-wal"
    refute_path_exists "#{copy}-shm"
  end

  def test_a_database_without_listed_tables_keeps_its_other_rows
    build_dev_database(File.join(@repo, "storage/development.sqlite3"), with_tokens: false)

    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
    copy = File.join(worktree_path(stdout), "storage/development.sqlite3")
    assert_equal [ [ 1, "keep me" ] ], database_rows(copy, "SELECT id, body FROM notes")
  end

  def test_a_directory_entry_holding_a_sqlite3_file_is_scrubbed
    File.write(File.join(@repo, ".worktreeinclude"), "data/\n")
    build_dev_database(File.join(@repo, "data/app.sqlite3"))
    File.write(File.join(@repo, "data/readme.txt"), "plain\n")

    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
    copy = File.join(worktree_path(stdout), "data")
    assert_equal 0, database_rows(File.join(copy, "app.sqlite3"), "SELECT COUNT(*) FROM google_oauth_tokens").dig(0, 0)
    assert_no_marker File.binread(File.join(copy, "app.sqlite3")), "the clone's data/app.sqlite3"
    assert_equal "plain\n", File.read(File.join(copy, "readme.txt"))
  end

  # A symlinked source would make the scrub open the link target, i.e. empty the primary's real tables.
  def test_a_symlinked_source_database_is_refused_and_its_target_is_left_untouched
    target = File.join(@repo, "elsewhere/real.sqlite3")
    build_dev_database(target)
    FileUtils.rm_f(File.join(@repo, "storage/development.sqlite3"))
    File.symlink(target, File.join(@repo, "storage/development.sqlite3"))

    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree must still succeed: #{stderr}"
    assert_equal 1, database_rows(target, "SELECT COUNT(*) FROM google_oauth_tokens").dig(0, 0), "the link target was scrubbed"
    assert_equal [ [ 1, "keep me" ] ], database_rows(target, "SELECT id, body FROM notes")
    clone_database = File.join(worktree_path(stdout), "storage/development.sqlite3")
    refute File.exist?(clone_database), "the clone has the database"
    refute File.symlink?(clone_database), "the clone has a link"
    assert_match(%r{Warning: refusing .*storage/development\.sqlite3}, stderr)
    assert_no_marker stdout + stderr, "init-worktree's output"
  end

  def test_a_symlinked_sqlite3_file_inside_a_copied_directory_is_not_scrubbed_through_the_link
    File.write(File.join(@repo, ".worktreeinclude"), "data/\n")
    target = File.join(@repo, "elsewhere/real.sqlite3")
    build_dev_database(target)
    FileUtils.mkdir_p(File.join(@repo, "data"))
    File.symlink(target, File.join(@repo, "data/app.sqlite3"))

    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree must still succeed: #{stderr}"
    assert_equal 1, database_rows(target, "SELECT COUNT(*) FROM google_oauth_tokens").dig(0, 0), "the link target was scrubbed"
    copy = File.join(worktree_path(stdout), "data/app.sqlite3")
    refute File.exist?(copy), "the clone has the linked database"
    refute File.symlink?(copy), "the clone has a link"
    assert_match(%r{data/app\.sqlite3}, stderr)
  end

  def test_a_corrupt_source_database_is_removed_from_the_clone_with_a_warning_and_init_still_succeeds
    File.write(File.join(@repo, "storage/development.sqlite3"), "not a database #{MARKER_A}")

    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree must still succeed: #{stderr}"
    storage = File.join(worktree_path(stdout), "storage")
    refute_path_exists File.join(storage, "development.sqlite3")
    assert_empty Dir.glob(File.join(storage, "*")), "a temporary file or sidecar was left in the clone"
    assert_match(%r{Warning: removed .*storage/development\.sqlite3 from the clone: could not scrub its Google OAuth tokens}, stderr)
    assert_no_marker stdout + stderr, "init-worktree's output"
    assert_equal "not a database #{MARKER_A}", File.read(File.join(@repo, "storage/development.sqlite3")), "the source changed"
  end

  # The copy is made under a temporary name and moved into place only once scrubbed, so an interrupted init cannot
  # leave an unscrubbed database at the final path.
  def test_the_final_path_does_not_exist_while_the_scrub_runs
    probe = File.join(@root, "scrub-probe.log")
    real = File.join(@repo, ".sandbox/bin/db_helper_real")
    helper = File.join(@repo, ".sandbox/bin/db_helper")
    FileUtils.mv(helper, real)
    File.write(helper, <<~BASH)
      #!/usr/bin/env bash
      if [[ "${1:-}" == scrub_database ]]; then
        state=final-absent
        for final in #{File.join(@repo, ".sandbox/worktrees").shellescape}/*/storage/development.sqlite3; do
          if [[ -e "$final" ]]; then state=final-exists; fi
        done
        echo "$state $2" >> #{probe.shellescape}
      fi
      exec #{real.shellescape} "$@"
    BASH
    File.chmod(0o755, helper)

    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
    assert File.file?(probe), "scrub_database was never called"
    calls = File.readlines(probe, chomp: true)
    assert_equal [ "final-absent" ], calls.map { _1.split.first }.uniq, "the final path existed during the scrub: #{calls}"
    refute_equal File.join(worktree_path(stdout), "storage/development.sqlite3"), calls.first.split.last,
                 "the scrub must run on a temporary copy"
    assert File.file?(File.join(worktree_path(stdout), "storage/development.sqlite3")), "the scrubbed copy was not moved into place"
  end

  # Ctrl-C or kill during the scrub must not leave the token in the clone: the unscrubbed copy has to live outside it.
  # INT is not exercised: a harness started in the background inherits SIGINT as ignored, so init would survive it.
  %w[TERM HUP].each do |signal|
    define_method(:"test_an_init_interrupted_by_#{signal.downcase}_during_the_scrub_leaves_no_token_in_the_clone") do
      real = File.join(@repo, ".sandbox/bin/db_helper_real")
      helper = File.join(@repo, ".sandbox/bin/db_helper")
      FileUtils.mv(helper, real)
      File.write(helper, <<~BASH)
        #!/usr/bin/env bash
        if [[ "${1:-}" == scrub_database ]]; then
          kill -#{signal} "$PPID"
          sleep 1
          exit 1
        fi
        exec #{real.shellescape} "$@"
      BASH
      File.chmod(0o755, helper)

      _stdout, _stderr, status = run_init_worktree

      refute status.success?, "init-worktree survived the interruption"
      clones = Dir.glob(File.join(@repo, ".sandbox/worktrees/*"))
      files = clones.flat_map { |clone| Dir.glob(File.join(clone, "**/*"), File::FNM_DOTMATCH).select { File.file?(_1) && !File.symlink?(_1) } }
      leaked = files.select { |file| [ MARKER_A, MARKER_B ].any? { |marker| File.binread(file).include?(marker) } }
      assert_empty leaked, "unscrubbed token left in the clone: #{leaked}"
    end
  end

  # The unscrubbed staging copy holds the token, so it must not outlive the run, whatever way the run ends.
  def test_the_staging_directory_is_removed_after_a_successful_run
    scratch = File.join(@root, "scratch-tmp")
    FileUtils.mkdir_p(scratch)

    _, stderr, status = run_init_worktree("TMPDIR" => scratch)

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_empty Dir.glob(File.join(scratch, "init-worktree-scrub.*")), "the staging directory was left behind"
  end

  def test_the_staging_directory_is_removed_after_a_run_whose_database_could_not_be_scrubbed
    scratch = File.join(@root, "scratch-tmp")
    FileUtils.mkdir_p(scratch)
    File.write(File.join(@repo, "storage/development.sqlite3"), "not a database #{MARKER_A}")

    _, stderr, status = run_init_worktree("TMPDIR" => scratch)

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_empty Dir.glob(File.join(scratch, "init-worktree-scrub.*")), "the staging directory was left behind"
  end

  def test_the_staging_directory_is_private_while_the_scrub_runs
    scratch = File.join(@root, "scratch-tmp")
    probe = File.join(@root, "staging-mode.log")
    FileUtils.mkdir_p(scratch)
    real = File.join(@repo, ".sandbox/bin/db_helper_real")
    helper = File.join(@repo, ".sandbox/bin/db_helper")
    FileUtils.mv(helper, real)
    File.write(helper, <<~BASH)
      #!/usr/bin/env bash
      if [[ "${1:-}" == scrub_database ]]; then
        for directory in #{scratch.shellescape}/init-worktree-scrub.*; do
          stat -f '%Lp' "$directory" >> #{probe.shellescape} 2>/dev/null || stat -c '%a' "$directory" >> #{probe.shellescape}
        done
      fi
      exec #{real.shellescape} "$@"
    BASH
    File.chmod(0o755, helper)

    _, stderr, status = run_init_worktree("TMPDIR" => scratch)

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_equal [ "700" ], File.readlines(probe, chomp: true).uniq
  end

  %w[TERM HUP].each do |signal|
    define_method(:"test_the_staging_directory_is_removed_after_an_init_interrupted_by_#{signal.downcase}") do
      scratch = File.join(@root, "scratch-tmp")
      FileUtils.mkdir_p(scratch)
      real = File.join(@repo, ".sandbox/bin/db_helper_real")
      helper = File.join(@repo, ".sandbox/bin/db_helper")
      FileUtils.mv(helper, real)
      File.write(helper, <<~BASH)
        #!/usr/bin/env bash
        if [[ "${1:-}" == scrub_database ]]; then
          kill -#{signal} "$PPID"
          sleep 1
          exit 1
        fi
        exec #{real.shellescape} "$@"
      BASH
      File.chmod(0o755, helper)

      _, _, status = run_init_worktree("TMPDIR" => scratch)

      refute status.success?, "init-worktree survived the interruption"
      assert_empty Dir.glob(File.join(scratch, "init-worktree-scrub.*")), "the staging directory was left behind"
    end
  end

  def test_no_token_marker_reaches_stdout_or_stderr
    stdout, stderr, status = run_init_worktree

    assert status.success?, "init-worktree failed: #{stderr}"
    assert_no_marker stdout + stderr, "init-worktree's output"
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
    %w[init-worktree db_helper db_helper.rb].each do |file|
      FileUtils.cp(File.join(SANDBOX, "bin", file), File.join(@repo, ".sandbox/bin", file))
    end
    FileUtils.cp(File.join(STUB_BIN, "attach-worktree"), File.join(@repo, ".sandbox/bin/attach-worktree"))
    File.write(File.join(@repo, "README.md"), "repo\n")
    git(@repo, "add", "-A")
    git(@repo, "commit", "-m", "init")
    git(@repo, "push", "origin", "main")

    # Untracked local files, listed the way the real .worktreeinclude lists them.
    File.write(File.join(@repo, ".worktreeinclude"), <<~LIST)
      .env
      .env.local
      credentials.json
      token.yaml
      storage/development.sqlite3
    LIST
    %w[.env .env.local credentials.json token.yaml].each { |name| File.write(File.join(@repo, name), "secret\n") }
    FileUtils.mkdir_p(File.join(@repo, "storage"))
    build_dev_database(File.join(@repo, "storage/development.sqlite3"))
    # What the clone scrubs, as the real .sandbox/scrubbed_tables lists it.
    File.write(File.join(@repo, ".sandbox/scrubbed_tables"), "# emptied in clones\ngoogle_oauth_tokens\n")
  end

  MARKER_A = "TOKEN-MARKER-AAAA-7f3a9c".freeze
  MARKER_B = "TOKEN-MARKER-BBBB-51d2e8".freeze

  # A real SQLite dev database: the fail-closed scrub deletes anything it cannot open. The token row is overwritten
  # (marker A, then B) so the file also holds a stale version of it.
  def build_dev_database(path, with_tokens: true)
    FileUtils.mkdir_p(File.dirname(path))
    FileUtils.rm_f(path)
    database = SQLite3::Database.new(path)
    database.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)")
    database.execute("INSERT INTO notes (id, body) VALUES (1, 'keep me')")
    if with_tokens
      database.execute("CREATE TABLE google_oauth_tokens (id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, token TEXT NOT NULL)")
      database.execute("INSERT INTO google_oauth_tokens (key, token) VALUES ('gmail', ?)", [ MARKER_A ])
      database.execute("UPDATE google_oauth_tokens SET token = ? WHERE key = 'gmail'", [ MARKER_B ])
    end
    database.close
  end

  def database_rows(path, sql)
    database = SQLite3::Database.new(path)
    database.execute(sql)
  ensure
    database&.close
  end

  def assert_no_marker(text, where)
    [ MARKER_A, MARKER_B ].each { |marker| refute_includes text, marker, "#{marker} leaked into #{where}" }
  end

  # run_init_worktree("42", "STUB_GH_ISSUES" => json, chdir: dir)
  def run_init_worktree(*arguments, **environment)
    chdir = environment.delete(:chdir) || @repo
    Open3.capture3(
      {
        "HOME" => @home,
        "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"),
        "DB_HELPER_REPO_ROOT" => @repo,
        "GIT_CONFIG_GLOBAL" => File.join(@root, "gitconfig"),
        "STUB_TOOL_LOG" => @tool_log,
        "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}"
      }.merge(environment),
      File.join(@repo, ".sandbox/bin/init-worktree"),
      *arguments,
      chdir: chdir
    )
  end

  # Reuses a clone whose storage/ the agent replaced with a symlink out of it:
  # nothing may run in the clone, follow the symlink, or change the clone.
  def assert_reuse_leaves_the_clone_alone(*options)
    clone = create_clone("42", "STUB_GH_ISSUES" => ISSUES)
    escape = File.join(@root, "escape")
    FileUtils.mkdir_p(escape)
    FileUtils.rm_rf(File.join(clone, "storage"))
    File.symlink(escape, File.join(clone, "storage")) # where install_sandbox_files writes the dev database
    before = tree_checksums(clone)
    File.write(@tool_log, "")

    _, stderr, status = run_init_worktree(*options, "42", "STUB_GH_ISSUES" => ISSUES)

    assert status.success?, "init-worktree failed on reuse: #{stderr}"
    assert_empty tool_calls_in(clone), "git, mise, bundle or zed ran in or against the clone"
    assert_empty Dir.children(escape), "a planted symlink was followed on the host"
    assert_equal before, tree_checksums(clone), "reuse wrote into the clone"
  end

  # The stubs and the system PATH, minus every zed.
  def path_without_zed
    stubs = File.join(@root, "stubs-without-zed")
    FileUtils.mkdir_p(stubs)
    Dir.children(STUB_BIN).reject { _1 == "zed" }.each { File.symlink(File.join(STUB_BIN, _1), File.join(stubs, _1)) }
    system_dirs = ENV.fetch("PATH").split(File::PATH_SEPARATOR).reject { File.exist?(File.join(_1, "zed")) }
    [ stubs, *system_dirs ].join(File::PATH_SEPARATOR)
  end

  # Two empty directories outside the clone, for symlinks to aim at.
  def outside_targets
    [ "zed", "storage" ].map { File.join(@root, "outside-#{_1}").tap { |dir| FileUtils.mkdir_p(dir) } }
  end

  # When the Zed setup is refused, the window is not opened on the clone and
  # the output says Zed was skipped.
  def assert_zed_skipped(clone, output)
    opened = tool_calls.select { |tool, _, arguments| tool == "zed" && arguments.include?(clone) }
    assert_empty opened, "zed -n ran on a clone whose .zed setup was refused"
    assert_match(/Zed/, output, "the warning must mention Zed")
  end

  def registered?(identifier)
    _, _, status = Open3.capture3(
      { "DB_HELPER_DATABASE_PATH" => File.join(@root, "sandbox.sqlite"), "DB_HELPER_REPO_ROOT" => @repo },
      File.join(@repo, ".sandbox/bin/db_helper"), "get_worktree", identifier
    )
    status.success?
  end

  def assert_nothing_written_outside(*targets)
    targets.each { |target| assert_empty Dir.children(target), "the host wrote through a symlink into #{target}" }
  end

  # Runs init-worktree and returns the clone's path.
  def create_clone(*arguments, **environment)
    stdout, stderr, status = run_init_worktree(*arguments, **environment)
    assert status.success?, "init-worktree failed: #{stderr}"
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

  # Pushes a branch with the given files to origin from a separate checkout,
  # so neither the primary nor a clone sees it before init-worktree fetches.
  # A value of { link: target } commits a symlink to target instead of a file.
  def publish_branch(branch, files)
    other = File.join(@root, "other")
    git(@root, "clone", "-q", @origin, other) unless File.directory?(other)
    git(other, "switch", "-q", "-c", branch, "origin/main")
    files.each do |name, contents|
      path = File.join(other, name)
      contents.is_a?(Hash) ? File.symlink(contents.fetch(:link), path) : File.write(path, contents)
    end
    git(other, "add", "-A")
    git(other, "commit", "-q", "-m", "remote work")
    git(other, "push", "-q", "origin", branch)
  end

  # A value from the clone's own .git/config, read as a file (git does not
  # run in the clone), or nil when it is not set.
  def clone_config(clone, key)
    config = File.join(clone, ".git/config")
    assert File.file?(config), "#{clone} is not a standalone clone: no .git/config"
    output, status = Open3.capture2({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "config", "--file", config, "--get", key)
    status.success? ? output.strip : nil
  end

  # Plants what an agent could leave behind, without running any of it.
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

  # sha256 of the primary's .git/config and every file under .git/hooks.
  def primary_checksums
    files = [ File.join(@repo, ".git/config"), *Dir.glob(File.join(@repo, ".git/hooks/**/*")).select { File.file?(_1) } ]
    files.sort.to_h { [ _1, Digest::SHA256.file(_1).hexdigest ] }
  end

  # Every entry under the directory, symlinks not followed: type and content.
  def tree_checksums(directory)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: directory).reject { _1 == "." || _1.end_with?("/.") }.sort.to_h do |entry|
      path = File.join(directory, entry)
      digest = if File.symlink?(path) then File.readlink(path)
      elsif File.file?(path) then Digest::SHA256.file(path).hexdigest
      end
      [ entry, [ File.ftype(path), digest ] ]
    end
  end

  # [tool, cwd, arguments] for each attach-worktree run.
  def attach_calls
    tool_calls.select { |tool, _, _| tool == "attach-worktree" }
  end

  # [tool, cwd, arguments] calls the shims logged.
  def tool_calls
    return [] unless File.exist?(@tool_log)

    File.readlines(@tool_log, chomp: true).map { _1.split("\t", 3) }
  end

  # The logged calls that ran in, or were pointed at, the directory: by
  # working directory, `git -C`, `mise --cd`, or any argument naming it.
  def tool_calls_in(directory)
    tool_calls.select do |_tool, cwd, arguments|
      words = Shellwords.split(arguments) rescue arguments.split
      effective = words.each_with_index.reduce(cwd) { |dir, (word, index)| word == "-C" ? File.expand_path(words.fetch(index + 1, "."), dir) : dir }
      effective == directory || effective.start_with?("#{directory}/") || words.any? { _1.include?(directory) }
    end
  end

  # Real git on a temporary repository; returns stdout and fails loudly.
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

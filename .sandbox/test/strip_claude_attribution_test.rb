require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"

require_relative "../../script/strip_claude_attribution"

class StripClaudeAttributionTest < Minitest::Test
  REPO_ROOT = File.expand_path("../..", __dir__)
  SCRIPT = File.join(REPO_ROOT, "script/strip_claude_attribution.rb")
  HUSKY_DIR = File.join(REPO_ROOT, ".husky")

  def test_strips_co_authored_by_claude_and_trailing_blank_lines
    input = <<~MSG
      Ignore ImapSession#with_lock in mutant (GH #260)

      Co-Authored-By: Claude <noreply@anthropic.com>
    MSG

    assert_equal "Ignore ImapSession#with_lock in mutant (GH #260)\n", ClaudeAttribution.strip(input)
  end

  def test_strips_model_specific_claude_and_generated_with_lines_with_crlf
    input = "Summary\r\n\r\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\r\nCo-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>\r\n"

    assert_equal "Summary\n", ClaudeAttribution.strip(input)
  end

  def test_preserves_human_co_authors_and_inline_mentions
    input = <<~MSG
      Strip Co-Authored-By: Claude from commits

      Co-Authored-By: Jane Doe <jane@example.com>
    MSG

    refute ClaudeAttribution.present?(input)
    assert_equal input, ClaudeAttribution.strip(input)
  end

  def test_check_flag_exits_nonzero_when_present_and_zero_when_clean
    _, _, bad_status = Open3.capture3("ruby", SCRIPT, "--check", stdin_data: "Fix\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n")
    _, _, ok_status = Open3.capture3("ruby", SCRIPT, "--check", stdin_data: "Fix\n")

    assert_equal 1, bad_status.exitstatus
    assert_equal 0, ok_status.exitstatus
  end

  def test_prepare_commit_msg_strips_even_with_git_commit_no_verify
    Dir.mktmpdir("strip-attribution-git") do |dir|
      FileUtils.mkdir_p(File.join(dir, ".husky"))
      FileUtils.mkdir_p(File.join(dir, "script"))
      FileUtils.cp(SCRIPT, File.join(dir, "script/strip_claude_attribution.rb"))
      %w[prepare-commit-msg commit-msg].each do |hook|
        dest = File.join(dir, ".husky", hook)
        FileUtils.cp(File.join(HUSKY_DIR, hook), dest)
        File.chmod(0o755, dest)
      end

      run_git(dir, "init", "-q")
      run_git(dir, "config", "user.name", "Test User")
      run_git(dir, "config", "user.email", "test@example.com")
      run_git(dir, "config", "core.hooksPath", ".husky")

      File.write(File.join(dir, "a.txt"), "hello\n")
      run_git(dir, "add", "a.txt")
      run_git(dir, "commit", "--no-verify", "-q", "-m", "Fix bug\n\nCo-Authored-By: Claude <noreply@anthropic.com>")

      message = run_git(dir, "log", "-1", "--format=%B")
      assert_equal "Fix bug", message.strip
    end
  end

  private

  def run_git(dir, *args)
    stdout, stderr, status = Open3.capture3({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", *args, chdir: dir)
    assert status.success?, "git #{args.join(" ")} failed: #{stderr}"
    stdout
  end
end

require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"

begin
  require_relative "../bin/sandbox_network"
rescue LoadError => error
  HELPER_LOAD_ERROR = error
end

# .sandbox/gateway/cred-read.sh, installed in the gateway as /usr/local/bin/gateway-cred-read (GH #268):
#
#   gateway-cred-read [--check] [--prefix P] [--basic USER] NAME
#
# nono runs it as a `cmd://` credential_capture command, and `sandbox-network load-credentials` runs it with
# --check. It reads ${GATEWAY_CRED_DIR:-/run/creds}/NAME, which `gateway-cred-store` wrote, and prints the
# value (prefixed with USER: for basic auth) with the printf builtin, so the value never reaches an argv.
# Nothing goes to stdout on failure, and stderr never holds a value.
class GatewayCredReadTest < Minitest::Test
  SCRIPT = File.expand_path("../gateway/cred-read.sh", __dir__)
  NAME = "GH_TOKEN".freeze
  PAT = "github_pat_test_read_value".freeze
  # Other credentials in the same directory: their values must never be printed.
  OTHERS = { "OPENAI_API_KEY" => "sk-test-other-openai", "MISTRAL_API_KEY" => "test-other-mistral" }.freeze

  def setup
    @workspace = Dir.mktmpdir("gateway-cred-read")
    @dir = File.join(@workspace, "creds")
    Dir.mkdir(@dir, 0o700)
    File.write(File.join(@dir, NAME), PAT)
    OTHERS.each { |name, value| File.write(File.join(@dir, name), value) }
  end

  def teardown
    FileUtils.remove_entry(@workspace) if @workspace
  end

  def test_script_is_valid_bash
    _, stderr, status = Open3.capture3("bash", "-n", script)

    assert status.success?, stderr
  end

  def test_prints_the_value_without_a_newline
    stdout, stderr, status = run_script(NAME)

    assert status.success?, stderr
    assert_equal PAT, stdout
  end

  def test_prints_a_multi_line_value_byte_for_byte
    File.binwrite(File.join(@dir, NAME), "a\nb é\n")
    stdout, stderr, status = run_script(NAME)

    assert status.success?, stderr
    assert_equal "a\nb é\n".b, stdout.b
  end

  def test_basic_prefixes_the_value_with_the_user
    stdout, stderr, status = run_script("--basic", "x-access-token", NAME)

    assert status.success?, stderr
    assert_equal "x-access-token:#{PAT}", stdout
  end

  def test_prefix_accepts_a_value_that_starts_with_it
    stdout, stderr, status = run_script("--prefix", "github_pat_", NAME)

    assert status.success?, stderr
    assert_equal PAT, stdout
  end

  def test_prefix_and_basic_combine_as_the_github_git_capture_runs_them
    stdout, stderr, status = run_script("--prefix", "github_pat_", "--basic", "x-access-token", NAME)

    assert status.success?, stderr
    assert_equal "x-access-token:#{PAT}", stdout
  end

  def test_prefix_refuses_a_value_without_it_and_keeps_every_value_out_of_the_output
    File.write(File.join(@dir, NAME), "ghp_classic_value")
    stdout, stderr, status = run_script("--prefix", "github_pat_", NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, NAME
    assert_no_values stderr, "ghp_classic_value"
  end

  def test_selects_the_named_credential_among_several
    stdout, stderr, status = run_script("MISTRAL_API_KEY")

    assert status.success?, stderr
    assert_equal OTHERS.fetch("MISTRAL_API_KEY"), stdout
  end

  def test_check_succeeds_silently_for_a_good_value
    stdout, stderr, status = run_script("--check", "--prefix", "github_pat_", NAME)

    assert status.success?, stderr
    assert_empty stdout
    assert_no_values stderr
  end

  def test_check_succeeds_silently_with_basic
    stdout, stderr, status = run_script("--check", "--prefix", "github_pat_", "--basic", "x-access-token", NAME)

    assert status.success?, stderr
    assert_empty stdout
    assert_no_values stderr
  end

  def test_check_fails_silently_for_a_refused_prefix
    File.write(File.join(@dir, NAME), "ghp_classic_value")
    stdout, stderr, status = run_script("--check", "--prefix", "github_pat_", NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_no_values stderr, "ghp_classic_value"
  end

  def test_check_fails_for_a_credential_that_is_not_loaded
    stdout, stderr, status = run_script("--check", "ABSENT_KEY")

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "ABSENT_KEY"
  end

  def test_a_missing_file_fails_naming_the_credential_and_the_command_that_loads_it
    stdout, stderr, status = run_script("ABSENT_KEY")

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "ABSENT_KEY is not loaded"
    assert_includes stderr, "sandbox-network load-credentials"
    assert_no_values stderr
  end

  def test_a_missing_credential_directory_fails_the_same_way
    FileUtils.rm_rf(@dir)
    stdout, stderr, status = run_script(NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, NAME
  end

  def test_an_empty_file_fails_naming_the_credential_and_prints_nothing
    File.write(File.join(@dir, NAME), "")
    stdout, stderr, status = run_script(NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, NAME
    assert_no_values stderr
  end

  def test_a_name_is_matched_exactly_not_as_a_prefix_or_pattern
    [ "GH_TOKE", "GH_TOKEN_EXTRA", "GH_*", "*", "GH_?OKEN" ].each do |name|
      stdout, stderr, status = run_script(name)

      refute status.success?, name
      assert_empty stdout, name
      assert_no_values stderr
    end
  end

  def test_never_prints_another_credentials_value
    [ [ NAME ], [ "--check", NAME ], [ "ABSENT_KEY" ], [ "--prefix", "nope_", NAME ] ].each do |arguments|
      stdout, stderr, = run_script(*arguments)

      OTHERS.each_value do |value|
        refute_includes stdout + stderr, value, arguments.inspect
      end
    end
  end

  # Names that are not environment-variable shaped are refused before any read, so a path never leaves the directory.
  def test_refuses_an_invalid_name_before_any_read
    File.write(File.join(@workspace, "x"), "outside-value")
    [ "gh-token", "1X", "A;B", "a_b", "A B", "A$(id)", "../x", "../../etc/passwd", "" ].each do |name|
      stdout, stderr, status = run_script(name)

      assert_equal 1, status.exitstatus, name.inspect
      assert_empty stdout, name.inspect
      refute_includes stderr, "outside-value"
    end
  end

  def test_refuses_an_option_without_its_value
    [ [ "--prefix" ], [ "--basic" ], [ NAME, "--prefix" ], [ NAME, "--basic" ] ].each do |arguments|
      stdout, stderr, status = run_script(*arguments)

      assert_equal 1, status.exitstatus, arguments.inspect
      assert_empty stdout, arguments.inspect
      assert_match(/needs a (?:value|user)/, stderr, arguments.inspect)
    end
  end

  def test_refuses_a_wrong_argument_count_and_an_unknown_option
    {
      [] => "usage",
      [ "--check" ] => "usage",
      [ NAME, "EXTRA_KEY" ] => "usage",
      [ "--bogus", NAME ] => "unexpected argument: --bogus"
    }.each do |arguments, message|
      stdout, stderr, status = run_script(*arguments)

      assert_equal 1, status.exitstatus, arguments.inspect
      assert_empty stdout, arguments.inspect
      assert_includes stderr, message, arguments.inspect
    end
  end

  def test_prints_with_the_printf_builtin_and_never_talks_to_1password
    text = File.read(script).lines.reject { _1.lstrip.start_with?("#") }.join

    refute_match(/\becho\b/, text, "echo could interpret a value")
    refute_match(/\bop\b|\bjq\b/, text, "the gateway never talks to 1Password")
  end

  def test_default_directory_is_where_the_gateway_mounts_the_tmpfs
    flunk "sandbox_network.rb is not implemented yet: #{HELPER_LOAD_ERROR.message}" if defined?(HELPER_LOAD_ERROR)
    arguments = SandboxNetwork.gateway_run_args("10.89.7.2", "fingerprint", "/state")
    tmpfs = arguments.each_cons(2).find { |flag, value| flag == "--tmpfs" && value.start_with?("/run/creds") }&.last
    default = File.read(script)[/\$\{GATEWAY_CRED_DIR:-([^}]+)\}/, 1]

    assert tmpfs, "gateway_run_args has no --tmpfs for the credential directory: #{arguments}"
    assert_equal tmpfs.split(":").first, default
  end

  private

  def script
    flunk "#{SCRIPT} does not exist yet" unless File.file?(SCRIPT)
    SCRIPT
  end

  # run_script("--check", "GH_TOKEN") -> [stdout, stderr, status]
  def run_script(*arguments)
    Open3.capture3({ "GATEWAY_CRED_DIR" => @dir }, "bash", script, *arguments)
  end

  def assert_no_values(text, *extra)
    ([ PAT ] + OTHERS.values + extra).each { refute_includes text, _1 }
  end
end

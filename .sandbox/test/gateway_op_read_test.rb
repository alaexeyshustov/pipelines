require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "sandbox_fixtures"

begin
  require_relative "../bin/sandbox_network"
rescue LoadError => error
  HELPER_LOAD_ERROR = error
end

# .sandbox/gateway/op-read.sh, installed in the gateway as /usr/local/bin/gateway-op-read:
#
#   gateway-op-read [--check] [--prefix P] [--basic USER] op://vault/item/field
#
# nono runs it as a `cmd://` credential_capture command. It reads the service-account
# token from ${GATEWAY_OP_TOKEN_FILE:-/run/gateway/op-token}, runs
# `op read --no-newline -- <uri>` with that token in op's environment only, and prints
# the value (optionally prefixed with USER: for basic auth). Run here against the stub op.
class GatewayOpReadTest < Minitest::Test
  SCRIPT = File.expand_path("../gateway/op-read.sh", __dir__)
  STUB_BIN = File.expand_path("support", __dir__)
  URI_GITHUB = "op://pipelines-sandbox-agent/github/token".freeze
  TOKEN = "ops_wrapper_secret".freeze
  PAT = "github_pat_real_value".freeze

  def setup
    @workspace = Dir.mktmpdir("gateway-op-read")
    @token_file = File.join(@workspace, "op-token")
    SandboxFixtures.write_secret(@token_file, "#{TOKEN}\n")
    @log = File.join(@workspace, "op.log")
  end

  def teardown
    FileUtils.remove_entry(@workspace) if @workspace
  end

  def test_script_is_valid_bash
    _, stderr, status = Open3.capture3("bash", "-n", script)

    assert status.success?, stderr
  end

  def test_prints_the_value_without_a_newline
    stdout, stderr, status = run_script(URI_GITHUB)

    assert status.success?, stderr
    assert_equal PAT, stdout
  end

  def test_basic_prefixes_the_value_with_the_user
    stdout, stderr, status = run_script("--basic", "x-access-token", URI_GITHUB)

    assert status.success?, stderr
    assert_equal "x-access-token:#{PAT}", stdout
  end

  def test_prefix_accepts_a_value_that_starts_with_it
    stdout, stderr, status = run_script("--prefix", "github_pat_", URI_GITHUB)

    assert status.success?, stderr
    assert_equal PAT, stdout
  end

  def test_prefix_refuses_a_value_without_it_and_keeps_the_value_out_of_the_output
    stdout, stderr, status = run_script("--prefix", "github_pat_", URI_GITHUB, items: { URI_GITHUB => "ghp_classic_value" })

    assert_equal 1, status.exitstatus
    assert_empty stdout
    refute_includes stderr, "ghp_classic_value"
  end

  def test_check_succeeds_silently_for_a_good_value
    stdout, stderr, status = run_script("--check", "--prefix", "github_pat_", URI_GITHUB)

    assert status.success?, stderr
    assert_empty stdout
  end

  def test_check_fails_silently_for_a_refused_prefix
    stdout, _, status = run_script("--check", "--prefix", "github_pat_", URI_GITHUB, items: { URI_GITHUB => "ghp_classic_value" })

    assert_equal 1, status.exitstatus
    assert_empty stdout
  end

  def test_check_fails_silently_when_op_fails
    stdout, _, status = run_script("--check", URI_GITHUB, environment: { "STUB_OP_FAILURE" => "true" })

    assert_equal 1, status.exitstatus
    assert_empty stdout
  end

  def test_fails_when_op_cannot_read_the_item
    stdout, _, status = run_script("op://pipelines-sandbox-agent/missing/token")

    refute status.success?
    assert_empty stdout
  end

  def test_fails_without_a_token_file
    FileUtils.rm_f(@token_file)
    stdout, _, status = run_script(URI_GITHUB)

    assert_equal 1, status.exitstatus
    assert_empty stdout
  end

  def test_passes_op_exactly_read_no_newline_and_the_reference
    _, stderr, status = run_script("--prefix", "github_pat_", "--basic", "x-access-token", URI_GITHUB)

    assert status.success?, stderr
    assert_equal [ [ "read", "--no-newline", "--", URI_GITHUB ] ], op_calls.map { _1.fetch("argv") }
  end

  def test_runs_op_with_the_token_a_private_config_dir_no_cache_and_no_proxy_password
    _, stderr, status = run_script(URI_GITHUB, environment: { "NONO_PROXY_PASS" => "proxy-secret" })
    call = op_calls.fetch(0)
    environment = call.fetch("env")

    assert status.success?, stderr
    assert_equal TOKEN, environment.fetch("OP_SERVICE_ACCOUNT_TOKEN")
    assert_equal "false", environment.fetch("OP_CACHE")
    assert environment.fetch("OP_CONFIG_DIR").to_s.start_with?("/tmp/"), environment.inspect
    assert_equal "700", call.fetch("config_dir_mode")
    assert_nil environment.fetch("NONO_PROXY_PASS")
  end

  def test_never_prints_the_token
    [ [ URI_GITHUB ], [ "--check", URI_GITHUB ], [ "op://pipelines-sandbox-agent/missing/token" ] ].each do |arguments|
      stdout, stderr, = run_script(*arguments)

      refute_includes stdout + stderr, TOKEN, arguments.inspect
    end
  end

  def test_refuses_an_option_without_its_value_and_never_calls_op
    [ [ "--prefix" ], [ "--basic" ], [ URI_GITHUB, "--prefix" ], [ URI_GITHUB, "--basic" ] ].each do |arguments|
      stdout, stderr, status = run_script(*arguments)

      assert_equal 1, status.exitstatus, arguments.inspect
      assert_empty stdout, arguments.inspect
      assert_match(/needs a (?:value|user)/, stderr, arguments.inspect)
    end
    refute_path_exists @log
  end

  def test_refuses_two_references_an_unexpected_argument_and_a_missing_reference
    other = "op://pipelines-sandbox-agent/openai/credential"
    {
      [ URI_GITHUB, other ] => "only one",
      [ "--bogus", URI_GITHUB ] => "unexpected argument: --bogus",
      [ "https://example.com", URI_GITHUB ] => "unexpected argument",
      [ "--check" ] => "usage"
    }.each do |arguments, message|
      stdout, stderr, status = run_script(*arguments)

      assert_equal 1, status.exitstatus, arguments.inspect
      assert_empty stdout, arguments.inspect
      assert_includes stderr, message, arguments.inspect
    end
    refute_path_exists @log
  end

  def test_refuses_an_empty_token_file_before_calling_op
    File.write(@token_file, "")
    stdout, stderr, status = run_script(URI_GITHUB)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "empty"
    refute_path_exists @log
  end

  def test_refuses_an_empty_value_and_never_prints_it
    stdout, stderr, status = run_script(URI_GITHUB, items: { URI_GITHUB => "" })

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "is empty"
  end

  def test_removes_its_temporary_op_config_dir_on_success_and_on_failure
    [ [ URI_GITHUB, {} ], [ URI_GITHUB, { "STUB_OP_FAILURE" => "true" } ], [ "--prefix", "nope_", URI_GITHUB, {} ] ].each do |*arguments, environment|
      FileUtils.rm_f(@log)
      run_script(*arguments, environment: environment)
      config_dir = op_calls.fetch(0).fetch("env").fetch("OP_CONFIG_DIR")

      assert config_dir.start_with?("/tmp/gateway-op."), config_dir
      refute_path_exists config_dir, "left behind after #{arguments.inspect} #{environment.inspect}"
    end
  end

  def test_default_token_path_is_where_the_gateway_mounts_it
    flunk "sandbox_network.rb is not implemented yet: #{HELPER_LOAD_ERROR.message}" if defined?(HELPER_LOAD_ERROR)
    arguments = SandboxNetwork.gateway_run_args("10.89.7.2", "fingerprint", "/state")
    mount = arguments.find { _1.include?("src=/state/op-token,") }
    default = File.read(script)[/\$\{GATEWAY_OP_TOKEN_FILE:-([^}]+)\}/, 1]

    assert mount, "gateway_run_args does not mount op-token: #{arguments}"
    assert_equal mount[/dst=([^,]+)/, 1], default
  end

  private

  def script
    flunk "#{SCRIPT} does not exist yet" unless File.file?(SCRIPT)
    SCRIPT
  end

  # run_script("--check", "op://...", items: {...}, environment: {...}) -> [stdout, stderr, status]
  def run_script(*arguments, items: { URI_GITHUB => PAT }, environment: {})
    Open3.capture3(
      {
        "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}",
        "GATEWAY_OP_TOKEN_FILE" => @token_file,
        "STUB_OP_ITEMS" => JSON.generate(items),
        "STUB_OP_LOG" => @log,
        "NONO_PROXY_PASS" => "caller-proxy-password"
      }.merge(environment),
      "bash", script, *arguments
    )
  end

  def op_calls
    flunk "op was never called" unless File.exist?(@log)
    File.readlines(@log, chomp: true).map { JSON.parse(_1) }
  end
end

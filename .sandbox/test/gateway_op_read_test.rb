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
#   gateway-op-read [--check] [--prefix P] [--basic USER] <environment> <NAME>
#
# nono runs it as a `cmd://` credential_capture command. It reads the service-account
# token from ${GATEWAY_OP_TOKEN_FILE:-/run/gateway/op-token}, runs
# `op environment secret list <environment> --reveal --format=json` with that token in
# op's environment only, selects the one secret named NAME with jq and prints its value
# (optionally prefixed with USER: for basic auth). Other secrets never leave the wrapper.
# Run here against the stub op.
class GatewayOpReadTest < Minitest::Test
  SCRIPT = File.expand_path("../gateway/op-read.sh", __dir__)
  STUB_BIN = File.expand_path("support", __dir__)
  ENVIRONMENT = "pipelines".freeze
  NAME = "GH_TOKEN".freeze
  TOKEN = "ops_wrapper_secret".freeze
  PAT = "github_pat_real_value".freeze
  # Other secrets in the same Environment: their values must never leave the wrapper.
  OTHERS = {
    "OPENAI_API_KEY" => "sk-other-openai-value", "MISTRAL_API_KEY" => "other-mistral-value",
    "YAHOO_APP_PASSWORD" => "other-yahoo-password", "ANTHROPIC_API_KEY" => "sk-ant-other-value"
  }.freeze
  SECRETS = { NAME => PAT }.merge(OTHERS).freeze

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
    stdout, stderr, status = run_script(ENVIRONMENT, NAME)

    assert status.success?, stderr
    assert_equal PAT, stdout
  end

  def test_basic_prefixes_the_value_with_the_user
    stdout, stderr, status = run_script("--basic", "x-access-token", ENVIRONMENT, NAME)

    assert status.success?, stderr
    assert_equal "x-access-token:#{PAT}", stdout
  end

  def test_prefix_accepts_a_value_that_starts_with_it
    stdout, stderr, status = run_script("--prefix", "github_pat_", ENVIRONMENT, NAME)

    assert status.success?, stderr
    assert_equal PAT, stdout
  end

  def test_selects_the_named_secret_among_several
    stdout, stderr, status = run_script(ENVIRONMENT, "MISTRAL_API_KEY")

    assert status.success?, stderr
    assert_equal OTHERS.fetch("MISTRAL_API_KEY"), stdout
  end

  def test_passes_op_exactly_the_environment_secret_list_arguments
    _, stderr, status = run_script("--prefix", "github_pat_", "--basic", "x-access-token", ENVIRONMENT, NAME)

    assert status.success?, stderr
    assert_equal [ %w[environment secret list pipelines --reveal --format=json] ], op_calls.map { _1.fetch("argv") }
  end

  def test_prefix_refuses_a_value_without_it_and_keeps_every_value_out_of_the_output
    stdout, stderr, status = run_script("--prefix", "github_pat_", ENVIRONMENT, NAME, secrets: SECRETS.merge(NAME => "ghp_classic_value"))

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_no_secret_values stderr, "ghp_classic_value"
  end

  def test_check_succeeds_silently_for_a_good_value
    stdout, stderr, status = run_script("--check", "--prefix", "github_pat_", ENVIRONMENT, NAME)

    assert status.success?, stderr
    assert_empty stdout
    assert_no_secret_values stderr
  end

  def test_check_fails_silently_for_a_refused_prefix
    stdout, stderr, status = run_script("--check", "--prefix", "github_pat_", ENVIRONMENT, NAME, secrets: SECRETS.merge(NAME => "ghp_classic_value"))

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_no_secret_values stderr, "ghp_classic_value"
  end

  def test_check_fails_silently_when_op_fails
    stdout, _, status = run_script("--check", ENVIRONMENT, NAME, environment: { "STUB_OP_FAILURE" => "true" })

    assert_equal 1, status.exitstatus
    assert_empty stdout
  end

  def test_fails_when_op_fails_and_prints_no_secret
    stdout, stderr, status = run_script(ENVIRONMENT, NAME, environment: { "STUB_OP_FAILURE" => "true" })

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_no_secret_values stderr
  end

  def test_fails_for_an_unknown_environment
    stdout, stderr, status = run_script("no-such-environment", NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_no_secret_values stderr
  end

  def test_a_name_missing_from_the_environment_fails_naming_only_the_environment_and_name
    stdout, stderr, status = run_script(ENVIRONMENT, "ABSENT_KEY")

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, ENVIRONMENT
    assert_includes stderr, "ABSENT_KEY"
    assert_no_secret_values stderr
  end

  def test_a_name_is_matched_exactly_not_as_a_prefix_or_pattern
    ["GH_TOKE", "GH_TOKEN_EXTRA", "GH_.*", ".*"].each do |name|
      stdout, stderr, status = run_script(ENVIRONMENT, name, secrets: SECRETS.merge("GH_TOKEN_2" => "sk-similar-name"))

      refute status.success?, name
      assert_empty stdout, name
      assert_no_secret_values stderr, "sk-similar-name"
    end
  end

  def test_fails_without_a_token_file
    FileUtils.rm_f(@token_file)
    stdout, stderr, status = run_script(ENVIRONMENT, NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_no_secret_values stderr
  end

  def test_runs_op_with_the_token_a_private_config_dir_no_cache_and_no_proxy_password
    _, stderr, status = run_script(ENVIRONMENT, NAME, environment: { "NONO_PROXY_PASS" => "proxy-secret" })
    call = op_calls.fetch(0)
    environment = call.fetch("env")

    assert status.success?, stderr
    assert_equal TOKEN, environment.fetch("OP_SERVICE_ACCOUNT_TOKEN")
    assert_equal "false", environment.fetch("OP_CACHE")
    assert environment.fetch("OP_CONFIG_DIR").to_s.start_with?("/tmp/"), environment.inspect
    assert_equal "700", call.fetch("config_dir_mode")
    assert_nil environment.fetch("NONO_PROXY_PASS")
  end

  def test_never_prints_the_token_or_another_secret
    [ [ ENVIRONMENT, NAME ], [ "--check", ENVIRONMENT, NAME ], [ ENVIRONMENT, "ABSENT_KEY" ], [ "other-env", NAME ] ].each do |arguments|
      stdout, stderr, = run_script(*arguments)

      refute_includes stdout + stderr, TOKEN, arguments.inspect
      OTHERS.each_value { refute_includes stdout + stderr, _1, arguments.inspect }
    end
  end

  # Names that are not environment-variable shaped are refused before op runs, so
  # nothing odd reaches jq.
  def test_refuses_an_invalid_name_before_calling_op
    [ "gh-token", "1X", "A;B", "a_b", "A B", "A$(id)", "" ].each do |name|
      stdout, stderr, status = run_script(ENVIRONMENT, name)

      assert_equal 1, status.exitstatus, name.inspect
      assert_empty stdout, name.inspect
      assert_no_secret_values stderr
    end
    refute_path_exists @log
  end

  def test_refuses_an_option_without_its_value_and_never_calls_op
    [ [ "--prefix" ], [ "--basic" ], [ ENVIRONMENT, NAME, "--prefix" ], [ ENVIRONMENT, NAME, "--basic" ] ].each do |arguments|
      stdout, stderr, status = run_script(*arguments)

      assert_equal 1, status.exitstatus, arguments.inspect
      assert_empty stdout, arguments.inspect
      assert_match(/needs a (?:value|user)/, stderr, arguments.inspect)
    end
    refute_path_exists @log
  end

  def test_refuses_a_wrong_argument_count_an_unknown_option_and_never_calls_op
    {
      [ ENVIRONMENT ] => "usage",
      [ ENVIRONMENT, NAME, "EXTRA" ] => "usage",
      [ "--check" ] => "usage",
      [ "--check", ENVIRONMENT ] => "usage",
      [ "--bogus", ENVIRONMENT, NAME ] => "unexpected argument: --bogus",
      [] => "usage"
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
    stdout, stderr, status = run_script(ENVIRONMENT, NAME)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "empty"
    refute_path_exists @log
  end

  def test_refuses_an_empty_value_and_never_prints_it
    stdout, stderr, status = run_script(ENVIRONMENT, NAME, secrets: SECRETS.merge(NAME => ""))

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, "is empty"
    assert_no_secret_values stderr
  end

  def test_removes_its_temporary_op_config_dir_on_success_and_on_failure
    [ [ [ ENVIRONMENT, NAME ], {} ], [ [ ENVIRONMENT, NAME ], { "STUB_OP_FAILURE" => "true" } ], [ [ "--prefix", "nope_", ENVIRONMENT, NAME ], {} ],
      [ [ ENVIRONMENT, "ABSENT_KEY" ], {} ] ].each do |arguments, environment|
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

  # No secret value, other than the allowed ones, appears in the text.
  def assert_no_secret_values(text, *extra)
    (OTHERS.values + [ PAT, TOKEN ] + extra).each { refute_includes text, _1 }
  end

  # run_script("--check", "pipelines", "GH_TOKEN", secrets: {...}, environment: {...}) -> [stdout, stderr, status]
  def run_script(*arguments, secrets: SECRETS, environment: {})
    Open3.capture3(
      {
        "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}",
        "GATEWAY_OP_TOKEN_FILE" => @token_file,
        "STUB_OP_ENVIRONMENTS" => JSON.generate(ENVIRONMENT => secrets),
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

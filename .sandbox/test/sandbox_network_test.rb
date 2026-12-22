require "minitest/autorun"
require "base64"
require "digest"
require "socket"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "tmpdir"
require "uri"
require_relative "sandbox_fixtures"

# The helper does not exist until it is implemented. Record the load failure
# and fail each helper-dependent test with it, instead of aborting the file.
begin
  require_relative "../bin/sandbox_network"
rescue LoadError => error
  HELPER_LOAD_ERROR = error
end

SANDBOX_DIR = File.expand_path("..", __dir__)
GATEWAY_DIR = File.join(SANDBOX_DIR, "gateway")
STUB_BIN = File.expand_path("support", __dir__)

# Contract the helper (.sandbox/bin/sandbox_network.rb) must satisfy. Pure
# functions live in `module SandboxNetwork`; inputs are the parsed JSON that
# podman prints (string keys) so no podman is needed for them:
#
#   SandboxNetwork::Error                          raised by every refusal
#   ruleset(interface)                             nft ruleset String
#   gateway_address(network)                       "10.89.7.2" for subnets[0].gateway 10.89.7.1
#   validate_network!(network)                     `network inspect` Hash: not internal, no DNS,
#                                                  options.metric == "200", sandbox label, and no
#                                                  other container on the gateway address
#   validate_gateway_owner!(container)             `container inspect` Hash: needs the egress label
#   validate_container_name!(name)                 agent container names for run-agent
#   active_connection_uri(connections, env)        CONTAINER_HOST > CONTAINER_CONNECTION > default
#   validate_firewall_target!(machines:, connection_uri:, host_os:)
#   validate_ca!(ca_dir)                           ca-cert.pem + ca-key.pem
#   PHANTOMS                                       {env name => fixed phantom value} the agent holds in place of secrets
#   agent_args(gateway_ip:, ca_cert:)              Array of `podman run` arguments
#   agent_fingerprint(gateway_ip:, ca_cert:, proxy_token:)  sha256 hex
#   gateway_fingerprint(sandbox_dir:, ca_cert:, proxy_token:)
#                                                  sha256 hex over helper + gateway/ + CA cert + proxy token
#   gateway_run_args(address, fingerprint, state)  `podman run` arguments of the gateway (credential tmpfs at /run/creds)
#   select_credentials(secrets, names)             [batch, warnings] from the parsed `op environment secret list` output
#   store_input(batch)                             the stdin `gateway-cred-store` reads: "NAME BASE64" lines and "END <count>"
#   prepare_state_dir(dir)                         creates it 0700, refuses a wider one
#   proxy_token(dir)                               hex password in dir/proxy-token (0600), stable
#   snapshot_policy(dir, source)                   atomic copy to dir/policy.json, returns its path
module HelperRequired
  def setup
    flunk "sandbox_network.rb is not implemented yet: #{HELPER_LOAD_ERROR.message}" if defined?(HELPER_LOAD_ERROR)
    super
  end
end

# Readers for the gateway sources, and the nono version gate, shared by the
# source tests below.
module GatewaySources
  private

  def policy_path = File.join(GATEWAY_DIR, "policy.json")

  def read_gateway(name)
    path = File.join(GATEWAY_DIR, name)
    flunk "#{path} does not exist yet" unless File.exist?(path)
    File.read(path)
  end

  def policy = JSON.parse(read_gateway("policy.json"))
  def entries = policy.dig("network", "allow_domain")
  def domain_of(entry) = entry.is_a?(Hash) ? entry.fetch("domain") : entry

  def endpoints(domain)
    entry = entries.find { domain_of(_1) == domain }
    flunk "#{domain} is not in the policy" unless entry.is_a?(Hash)
    entry.fetch("endpoints")
  end

  def containerfile_nono_version = read_gateway("Containerfile")[/^ARG NONO_VERSION=(\S+)$/, 1]

  # The nono-dependent tests run only on the version the gateway image pins.
  def skip_unless_gateway_nono
    pinned = containerfile_nono_version
    version, = Open3.capture2e("nono", "--version")
    skip "nono #{pinned} is not installed" unless pinned && version.match?(/\b#{Regexp.escape(pinned)}\b/)
    read_gateway("policy.json")
  rescue Errno::ENOENT
    skip "nono is not installed"
  end

  def nono_decision(url)
    stdout, = Open3.capture3("nono", "why", "--profile", policy_path, "--host", url, "--json")
    JSON.parse(stdout).fetch("status")
  end
end

class GatewaySourceTest < Minitest::Test
  include GatewaySources

  EXPECTED_DOMAINS = %w[
    rubygems.org index.rubygems.org registry.npmjs.org api.anthropic.com claude.ai platform.claude.com
    api.openai.com api.mistral.ai
    gmail.googleapis.com www.googleapis.com oauth2.googleapis.com cdn.playwright.dev
    playwright.download.prss.microsoft.com deb.debian.org github.com api.github.com
    *.actions.githubusercontent.com *.blob.core.windows.net storage.googleapis.com
  ].freeze
  GITHUB_REPOSITORIES = %w[alaexeyshustov/pipelines ruby/gem_rbs_collection rubysec/ruby-advisory-db].freeze

  def test_policy_is_a_named_profile_with_valid_json
    assert_equal "pipelines-sandbox-egress", policy.dig("meta", "name")
  end

  def test_policy_allows_exactly_the_documented_domains
    assert_equal EXPECTED_DOMAINS.sort, entries.map { domain_of(_1) }.sort
  end

  def test_gem_registries_allow_only_get_and_head
    %w[rubygems.org index.rubygems.org].each do |domain|
      rules = endpoints(domain)
      refute_empty rules, "#{domain} needs endpoint rules"
      assert_equal [ %w[GET HEAD] ], [ rules.map { _1.fetch("method") }.uniq.sort & %w[GET HEAD] ]
      assert_empty rules.map { _1.fetch("method") } - %w[GET HEAD], "#{domain} must not allow writes"
    end
  end

  # cdn.playwright.dev redirects Chrome for Testing there; the rest of the
  # host (any bucket, uploads) stays closed.
  def test_google_storage_allows_only_reads_of_chrome_for_testing
    rules = endpoints("storage.googleapis.com")

    assert_equal %w[GET HEAD], rules.map { _1.fetch("method") }.uniq.sort
    assert(rules.all? { _1.fetch("path").start_with?("/chrome-for-testing-public/") })
  end

  # nono refuses any intercepted path with an encoded slash, and pnpm fetches
  # every scoped package as /@scope%2Fname, so npm is tunnelled, not filtered.
  def test_npm_registry_is_a_plain_tunnelled_host
    assert_includes entries, "registry.npmjs.org"
  end

  def test_no_path_uses_brace_expansion
    paths = entries.grep(Hash).flat_map { |entry| entry.fetch("endpoints").map { _1.fetch("path") } }

    refute_empty paths
    assert_empty paths.grep(/[{}]/)
  end

  def test_github_git_paths_cover_each_repository_bare_and_recursive
    expected = GITHUB_REPOSITORIES.flat_map { |repo| [ "/#{repo}", "/#{repo}/**", "/#{repo}.git", "/#{repo}.git/**" ] }

    assert_equal expected.sort, endpoints("github.com").map { _1.fetch("path") }.uniq.sort
  end

  def test_github_api_is_limited_to_this_repository_and_graphql
    repo = "alaexeyshustov/pipelines"

    assert_equal [ "/graphql", "/repos/#{repo}", "/repos/#{repo}/**", "/user" ], endpoints("api.github.com").map { _1.fetch("path") }.uniq.sort
  end

  # `gh api user` needs it; read-only.
  def test_github_api_allows_only_get_on_user
    assert_equal [ "GET" ], endpoints("api.github.com").select { _1.fetch("path") == "/user" }.map { _1.fetch("method") }
  end

  def test_policy_passes_nono_validation
    skip_unless_gateway_nono
    stdout, stderr, status = Open3.capture3("nono", "profile", "validate", policy_path)

    assert status.success?, stdout + stderr
  end

  def test_policy_allows_the_user_endpoint_under_nono
    skip_unless_gateway_nono

    assert_equal "allowed", nono_decision("https://api.github.com/user")
  end

  def test_policy_allows_the_issue_examples_under_nono
    skip_unless_gateway_nono
    %w[
      https://github.com/alaexeyshustov/pipelines
      https://github.com/alaexeyshustov/pipelines.git/info/refs
      https://api.github.com/repos/alaexeyshustov/pipelines/issues/1
      https://api.github.com/graphql
      https://x.actions.githubusercontent.com
      https://storage.googleapis.com/chrome-for-testing-public/159.0.8154.6/linux64/chrome-linux64.zip
    ].each { |url| assert_equal "allowed", nono_decision(url), url }
  end

  def test_policy_denies_other_repositories_and_hosts_under_nono
    skip_unless_gateway_nono
    %w[
      https://github.com/openai/codex
      https://api.github.com/repos/other/repo
      https://example.com
    ].each { |url| assert_equal "denied", nono_decision(url), url }
  end

  def test_containerfile_pins_nono_and_verifies_checksums
    containerfile = read_gateway("Containerfile")

    assert_match(/^ARG NONO_VERSION=0\.84\.0$/, containerfile)
    assert_match(/^ARG NONO_SHA256_ARM64=537361bf7d6d442e393f7879c7dd0867a451141a0f7523857c5da068fe7a5d11$/, containerfile)
    assert_match(/^ARG NONO_SHA256_AMD64=2d113ca50d83caf8c8ce3e04a7cc563c5a7e27056f591eaf44dc0d555baf7b85$/, containerfile)
    assert_includes containerfile, "sha256sum --check"
    refute_includes containerfile, "SHA256SUMS.txt"
    assert_match(/\bsocat\b/, containerfile)
  end

  # The gateway never talks to 1Password: the host pushes the values (GH #268).
  def test_containerfile_has_no_1password_cli
    code = read_gateway("Containerfile").lines.reject { _1.lstrip.start_with?("#") }.join

    refute_match(/\bop\b/, code)
    refute_match(/agilebits|1password/i, code)
  end

  def test_containerfile_copies_both_credential_scripts_executable
    containerfile = read_gateway("Containerfile")

    assert_match(%r{^COPY\s+--chmod=0?755\s+cred-store\.sh\s+/usr/local/bin/gateway-cred-store$}, containerfile)
    assert_match(%r{^COPY\s+--chmod=0?755\s+cred-read\.sh\s+/usr/local/bin/gateway-cred-read$}, containerfile)
  end

  # The credential tmpfs is root-owned mode 700, and nono and `podman exec` both run as root (architect #15):
  # a USER line would lock nono out of it.
  def test_containerfile_has_no_user_line
    refute_match(/^\s*USER\b/i, read_gateway("Containerfile"))
  end

  def test_gateway_directory_holds_the_two_credential_scripts
    names = Dir.children(GATEWAY_DIR).sort

    assert_includes names, "cred-store.sh"
    assert_includes names, "cred-read.sh"
  end

  def test_entrypoint_runs_nono_proxy_verbosely_with_the_mounted_credentials
    entrypoint = read_gateway("entrypoint.sh")

    assert_includes entrypoint, "nono proxy -v"
    refute_includes entrypoint, "--silent"
    refute_includes entrypoint, "--pass"
    assert_includes entrypoint, "--port 3128"
    assert_includes entrypoint, "--listen 0.0.0.0"
    assert_includes entrypoint, "NONO_PROXY_PASS"
    assert_includes entrypoint, "/run/gateway/token"
    assert_includes entrypoint, "--profile /run/gateway/policy.json"
    assert_includes entrypoint, "--proxy-ca-cert /run/ca/ca-cert.pem"
    assert_includes entrypoint, "--proxy-ca-key /run/ca/ca-key.pem"
  end

  def test_entrypoint_keeps_every_writable_path_under_tmp
    entrypoint = read_gateway("entrypoint.sh")

    %w[HOME XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_RUNTIME_DIR].each do |variable|
      assert_match(%r{#{variable}=["']?/tmp\b}, entrypoint, "#{variable} must live under /tmp (read-only root filesystem)")
    end
  end

  def test_entrypoint_relays_ollama_and_supervises_both_children
    entrypoint = read_gateway("entrypoint.sh")

    assert_match(%r{socat TCP-LISTEN:11434,\S*\s+TCP:host\.containers\.internal:11434}, entrypoint)
    assert_includes entrypoint, "wait -n"
  end

  def test_entrypoint_is_valid_bash
    read_gateway("entrypoint.sh")
    _, stderr, status = Open3.capture3("bash", "-n", File.join(GATEWAY_DIR, "entrypoint.sh"))

    assert status.success?, stderr
  end
end

# Credential injection at the gateway (GH #268): the policy's credential routes,
# their `cmd://` captures, and the pairing with the allow list.
class GatewayCredentialTest < Minitest::Test
  include GatewaySources

  ROUTES = %w[github_api github_git mistral openai].freeze
  WRAPPER = "/usr/local/bin/gateway-cred-read".freeze
  UPSTREAMS = {
    "github_api" => "https://api.github.com", "github_git" => "https://github.com",
    "openai" => "https://api.openai.com", "mistral" => "https://api.mistral.ai"
  }.freeze
  ENV_VARS = { "github_api" => "GH_TOKEN", "github_git" => "GH_TOKEN", "openai" => "OPENAI_API_KEY", "mistral" => "MISTRAL_API_KEY" }.freeze
  GIT_RULES = [
    { "method" => "*", "path" => "/alaexeyshustov/pipelines.git/**" },
    { "method" => "GET", "path" => "/alaexeyshustov/pipelines/info/refs" },
    { "method" => "POST", "path" => "/alaexeyshustov/pipelines/git-upload-pack" },
    { "method" => "POST", "path" => "/alaexeyshustov/pipelines/git-receive-pack" }
  ].freeze
  V1_RULE = [ { "method" => "*", "path" => "/v1/**" } ].freeze

  def test_credentials_are_exactly_the_custom_credential_routes
    assert_equal ROUTES, custom_credentials.keys.sort
    assert_equal ROUTES, policy.dig("network", "credentials").sort
  end

  def test_routes_point_at_their_hosts_and_environment_variables
    assert_equal UPSTREAMS, custom_credentials.transform_values { _1.fetch("upstream") }
    assert_equal ENV_VARS, custom_credentials.transform_values { _1.fetch("env_var") }
  end

  def test_every_credential_key_is_a_cmd_capture_with_a_matching_entry
    custom_credentials.each do |name, route|
      assert_equal "cmd://#{name}", route.fetch("credential_key"), name
    end
    assert_equal ROUTES, capture.keys.sort
  end

  def test_the_repository_holds_only_references_never_values_or_op_keys
    json = read_gateway("policy.json")

    assert_empty custom_credentials.values.select { _1.fetch("credential_key", "").start_with?("op://") }
    refute_includes json, "op://"
    refute_includes json, "phantom_format"
    # "--prefix github_pat_" is an argument; a value is the prefix followed by token characters.
    values = json_strings(JSON.parse(json)).grep(/(?:github_pat_|\bsk-|\bops_)[A-Za-z0-9_-]/)

    assert_empty values, "the policy holds what looks like a credential value"
  end

  # The credentials sit in /run/creds, pushed by `sandbox-network load-credentials`; the capture only reads a file.
  # 30 s bounds how long a push takes to reach nono, and how long a cached failure could last (D9).
  def test_captures_run_the_cred_read_wrapper_on_the_routes_variable_with_ttl_30_and_timeout_5
    expected = {
      "github_api" => [ WRAPPER, "--prefix", "github_pat_", "GH_TOKEN" ],
      "github_git" => [ WRAPPER, "--prefix", "github_pat_", "--basic", "x-access-token", "GH_TOKEN" ],
      "openai" => [ WRAPPER, "OPENAI_API_KEY" ],
      "mistral" => [ WRAPPER, "MISTRAL_API_KEY" ]
    }

    assert_equal expected, capture.transform_values { _1.fetch("command") }
    capture.each do |name, entry|
      assert_equal custom_credentials.dig(name, "env_var"), entry.fetch("command").last, name
      assert_equal 30, entry.fetch("cache_ttl_secs"), name
      assert_equal 5, entry.fetch("timeout_secs"), name
    end
  end

  def test_no_capture_command_names_an_environment_or_op
    capture.each_value do |entry|
      refute_includes entry.fetch("command"), "pipelines"
      assert_empty entry.fetch("command").grep(/\bop\b/)
    end
  end

  # nono 0.84 accepts cache_ttl_secs 30 (it enforces only <= 3600) and refuses ttl_secs together with it.
  def test_policy_with_the_short_ttl_passes_nono_validation
    skip_unless_gateway_nono
    stdout, stderr, status = Open3.capture3("nono", "profile", "validate", policy_path)

    assert status.success?, stdout + stderr
    refute_includes capture.values.map { _1.fetch("cache_ttl_secs") }, 900
  end

  def test_github_git_injects_with_basic_auth_and_the_others_with_a_bearer_header
    assert_equal "basic_auth", custom_credentials.dig("github_git", "inject_mode")
    %w[github_api openai mistral].each do |name|
      route = custom_credentials.fetch(name)

      assert_equal "header", route.fetch("inject_mode", "header"), name
      assert_equal "Authorization", route.fetch("inject_header", "Authorization"), name
      assert_equal "Bearer {}", route.fetch("credential_format", "Bearer {}"), name
    end
  end

  # The route decides where the credential is injected; the allow entry decides
  # what is reachable at all.
  def test_each_route_host_has_an_allow_entry_that_contains_the_route_rules
    custom_credentials.each do |name, route|
      host = URI.parse(route.fetch("upstream")).host
      allowed = endpoints(host)
      rules = route.fetch("endpoint_rules")

      refute_empty rules, name
      uncovered = rules.reject { |rule| allowed.any? { covers?(_1, rule) } }

      assert_empty uncovered, "#{name}: route rules not covered by the allow entry for #{host}"
    end
  end

  def test_github_api_route_covers_every_allowed_api_endpoint
    assert_equal endpoints("api.github.com").sort_by(&:to_a), custom_credentials.dig("github_api", "endpoint_rules").sort_by(&:to_a)
  end

  def test_github_git_route_is_limited_to_this_repositorys_git_paths
    assert_equal GIT_RULES.sort_by(&:to_a), custom_credentials.dig("github_git", "endpoint_rules").sort_by(&:to_a)
  end

  def test_openai_and_mistral_allow_only_v1
    %w[api.openai.com api.mistral.ai].each { assert_equal V1_RULE, endpoints(_1), _1 }
    %w[openai mistral].each { assert_equal V1_RULE, custom_credentials.dig(_1, "endpoint_rules"), _1 }
  end

  def test_no_other_host_gets_a_credential
    hosts = custom_credentials.values.map { URI.parse(_1.fetch("upstream")).host }

    assert_empty hosts & %w[rubygems.org index.rubygems.org registry.npmjs.org api.anthropic.com]
    assert_equal %w[api.github.com api.mistral.ai api.openai.com github.com], hosts.uniq.sort
  end

  def test_proxy_banner_lists_each_route_intercepted_with_route_and_allow_rule_counts
    skip_unless_gateway_nono
    banner = proxy_banner
    routes = banner.scan(%r{^\s*(https://\S+) \| creds: (cmd://\S+) \S* ?\| intercept: on \| endpoint_rules: (\d+)}).map { |upstream, key, count| [ upstream, key, count.to_i ] }
    expected = custom_credentials.map do |name, route|
      host = URI.parse(route.fetch("upstream")).host
      [ route.fetch("upstream"), "cmd://#{name}", route.fetch("endpoint_rules").size + endpoints(host).size ]
    end

    assert_equal expected.sort, routes.sort, banner
  end

  # nono 0.84 also lists the allow-only hosts that have endpoints, as "creds: none".
  def test_proxy_banner_gives_no_credential_to_the_hosts_it_lists_as_creds_none
    skip_unless_gateway_nono
    credential_hosts = custom_credentials.values.map { URI.parse(_1.fetch("upstream")).host }
    bare = proxy_banner.scan(%r{^\s*https://(\S+?)(?::\d+)? \| creds: none\b}).flatten

    assert_empty bare & credential_hosts
  end

  private

  def json_strings(node)
    case node
    when String then [ node ]
    when Array then node.flat_map { json_strings(_1) }
    when Hash then node.flat_map { |key, value| json_strings(key) + json_strings(value) }
    else []
    end
  end

  # An allow endpoint covers a rule when the method is equal or "*" and the
  # path is equal or the allow path ends in "/**" and the rule lies beneath it.
  def covers?(allow, rule)
    return false unless allow.fetch("method") == "*" || allow.fetch("method") == rule.fetch("method")

    allow_path = allow.fetch("path")
    allow_path == rule.fetch("path") ||
      (allow_path.end_with?("/**") && rule.fetch("path").start_with?(allow_path.delete_suffix("**")))
  end

  def custom_credentials = policy.dig("network", "custom_credentials") || flunk("the policy has no network.custom_credentials")
  def capture = policy["credential_capture"] || flunk("the policy has no credential_capture")

  # Starts the proxy offline (cmd:// keys are not resolved at startup) and
  # returns what it prints before "Press Ctrl-C".
  def proxy_banner
    Dir.mktmpdir("nono-home") do |home|
      environment = { "HOME" => home, "NONO_NO_UPDATE_CHECK" => "1", "NONO_PROXY_PASS" => "banner-test" }
      Open3.popen2e(environment, "nono", "proxy", "--port", "0", "--profile", policy_path) do |stdin, output, thread|
        stdin.close
        lines = []
        reader = Thread.new { output.each_line { |line| lines << line; break if line.include?("Press Ctrl-C") } }
        reader.join(15)
        begin
          Process.kill("TERM", thread.pid)
        rescue Errno::ESRCH
          nil
        end
        reader.kill
        lines.join.gsub(/\e\[[\d;]*m/, "")
      end
    end
  end
end

# How nono 0.84 treats a `cmd://` capture that fails, driven offline (architect #2). This characterises nono; it
# does not test our code. The design needs a push to reach a request within the capture's TTL after the
# credential file appears: a gateway starts empty, requests get 503 until the next push, and a pushed value must
# then be usable. If nono cached the failure until it restarts, D9's fallback (a restart loop in the entrypoint)
# would be required.
#
# nono's reverse routes take an http:// upstream, so the route points at a local TCP server, the capture reads a
# temporary file with cat, and the client presents the session token the proxy hands out as its phantom.
class NonoFailedCaptureTest < Minitest::Test
  include GatewaySources

  SECRET = "nono-capture-test-value".freeze
  POLL_INTERVAL = 1
  # The gateway's TTL; the pushed value must be usable within it.
  def ttl = JSON.parse(read_gateway("policy.json")).dig("credential_capture", "openai", "cache_ttl_secs")

  def test_a_failed_capture_is_retried_and_the_value_is_usable_within_the_ttl_once_the_file_exists
    skip_unless_gateway_nono
    Dir.mktmpdir("nono-capture") do |directory|
      result = drive_nono(directory)

      assert_equal "503", result.fetch(:before), "a capture that fails must deny the request"
      assert_empty result.fetch(:upstream_before), "nothing may reach the upstream while the capture fails"
      assert_includes result.fetch(:log), "managed_credential_unavailable"
      assert result.fetch(:delay), "the value was not usable #{ttl + 10}s after the file appeared: nono caches the failure until it restarts (apply D9's fallback)"
      assert_operator result.fetch(:delay), :<=, ttl, "usable only #{result.fetch(:delay)}s after the file appeared; the TTL is #{ttl}s"
      assert_equal "Bearer #{SECRET}", result.fetch(:authorization)
      # What nono did, for the PR checklist (step 7 repeats it against the real gateway).
      behaviour = result.fetch(:delay) < 3 ? "retried at once" : "cached the failure for about #{result.fetch(:delay).round}s"
      puts "\nnono #{Open3.capture2e("nono", "--version").first.strip}: a failed capture was #{behaviour} (value usable #{result.fetch(:delay).round(1)}s after the file appeared)"
    end
  end

  private

  # Starts the upstream and nono, requests once before the file exists, creates it, then polls. Returns the
  # first status, what the upstream saw before the file, the seconds until the upstream saw the injected value
  # (nil if it never did) and nono's log.
  def drive_nono(directory)
    secret_file = File.join(directory, "secret")
    seen = Queue.new
    upstream = TCPServer.new("127.0.0.1", 0)
    serve(upstream, seen)
    policy = File.join(directory, "policy.json")
    File.write(policy, JSON.generate(probe_policy(upstream.addr[1], secret_file)))
    connection_info = File.join(directory, "info.json")
    environment = { "HOME" => directory, "NONO_NO_UPDATE_CHECK" => "1" }

    Open3.popen2e(environment, "nono", "proxy", "-v", "--port", "0", "--profile", policy, "--connection-info", connection_info) do |stdin, output, thread|
      stdin.close
      lines = []
      reader = Thread.new { output.each_line { lines << _1 } }
      begin
        flunk "nono did not start: #{lines.join}" unless wait_for(connection_info)
        info = JSON.parse(File.read(connection_info)).fetch("env")
        base = URI.parse(info.fetch("PROBE_BASE_URL"))
        request = -> { Net::HTTP.start(base.host, base.port, open_timeout: 10, read_timeout: 10) { _1.get("#{base.path}/x", "Authorization" => "Bearer #{info.fetch("PROBE_KEY")}") }.code }

        before = request.call
        upstream_before = drain(seen)
        File.write(secret_file, SECRET)
        created = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        delay = nil
        authorization = nil
        ((ttl + 10) / POLL_INTERVAL).times do
          request.call
          authorization = drain(seen).find { _1.include?(SECRET) }
          if authorization
            delay = Process.clock_gettime(Process::CLOCK_MONOTONIC) - created
            break
          end
          sleep POLL_INTERVAL
        end
        { before: before, upstream_before: upstream_before, delay: delay, authorization: authorization&.sub(/\Aauthorization:\s*/i, "")&.strip,
          log: lines.join.gsub(/\e\[[\d;]*m/, "") }
      ensure
        begin
          Process.kill("TERM", thread.pid)
        rescue Errno::ESRCH
          nil
        end
        reader.kill
        upstream.close
      end
    end
  end

  def probe_policy(port, secret_file)
    {
      "meta" => { "name" => "nono-failed-capture-probe" },
      "network" => {
        "allow_domain" => [], "credentials" => [ "probe" ],
        "custom_credentials" => { "probe" => {
          "upstream" => "http://127.0.0.1:#{port}", "credential_key" => "cmd://probe", "env_var" => "PROBE_KEY",
          "endpoint_rules" => [ { "method" => "*", "path" => "/**" } ]
        } }
      },
      "credential_capture" => { "probe" => { "command" => [ "/bin/cat", secret_file ], "timeout_secs" => 5, "cache_ttl_secs" => ttl } }
    }
  end

  # A one-line HTTP server that records each request's Authorization header.
  def serve(server, seen)
    Thread.new do
      loop do
        client = server.accept
        header = +""
        while (line = client.gets) && line != "\r\n"
          header << line
        end
        seen << header[/^authorization:.*$/i].to_s
        client.write "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
        client.close
      end
    rescue IOError, Errno::EBADF
      nil
    end
  end

  def drain(queue)
    items = []
    items << queue.pop(true) until queue.empty?
    items
  end

  def wait_for(path)
    40.times do
      return true if File.exist?(path)

      sleep 0.25
    end
    false
  end
end

class SandboxNetworkUnitTest < Minitest::Test
  include HelperRequired

  # Fixed placeholders the agent holds instead of the real secrets; the gateway
  # injects the real ones. Not secrets themselves.
  EXPECTED_PHANTOMS = {
    "GH_TOKEN" => "github_pat_sandbox_phantom", "OPENAI_API_KEY" => "sk-sandbox-phantom", "MISTRAL_API_KEY" => "sandbox-phantom"
  }.freeze

  def setup
    super
    @workspace = Dir.mktmpdir("sandbox-network-test")
  end

  def teardown
    FileUtils.remove_entry(@workspace) if @workspace
  end

  # ruleset

  def test_ruleset_has_the_prelude_and_both_chains_at_priority_minus_20
    rules = SandboxNetwork.ruleset("podman7")

    assert_includes rules, "add table inet pipelines_sandbox"
    assert_includes rules, "flush table inet pipelines_sandbox"
    assert_match(/chain input\s*\{\s*type filter hook input priority -20;/, rules)
    assert_match(/chain forward\s*\{\s*type filter hook forward priority -20;/, rules)
  end

  def test_ruleset_accepts_established_replies_before_dropping_in_each_chain
    rules = SandboxNetwork.ruleset("podman7")
    input = rules[/chain input.*?(?=chain forward)/m]
    forward = rules[/chain forward.*/m]
    accept = 'iifname "podman7" ct state established,related accept'
    drop = 'iifname "podman7" drop'

    [ input, forward ].each do |chain|
      assert_includes chain, accept
      assert_includes chain, drop
      assert_operator chain.index(accept), :<, chain.index(drop)
    end
  end

  def test_ruleset_rejects_an_interface_name_that_could_inject_rules
    assert_raises(SandboxNetwork::Error) { SandboxNetwork.ruleset('podman0"; flush ruleset') }
  end

  # network

  def test_gateway_address_is_the_bridge_gateway_plus_one
    assert_equal "10.89.7.2", SandboxNetwork.gateway_address(network)
  end

  def test_gateway_address_needs_an_ipv4_subnet
    assert_raises(SandboxNetwork::Error) { SandboxNetwork.gateway_address(network("subnets" => [ { "subnet" => "fd00::/64", "gateway" => "fd00::1" } ])) }
    assert_raises(SandboxNetwork::Error) { SandboxNetwork.gateway_address(network("subnets" => [])) }
    assert_raises(SandboxNetwork::Error) { SandboxNetwork.gateway_address(network.tap { _1.delete("subnets") }) }
  end

  def test_validate_network_accepts_the_managed_network
    SandboxNetwork.validate_network!(network)
  end

  def test_validate_network_refuses_unsafe_or_unmanaged_networks
    {
      "internal" => network("internal" => true),
      "DNS-enabled" => network("dns_enabled" => true),
      "wrong metric" => network("options" => { "metric" => "100" }),
      "missing options" => network.tap { _1.delete("options") },
      "missing label" => network.tap { _1.delete("labels") },
      "wrong label" => network("labels" => { "io.pipelines.sandbox.network" => "other" })
    }.each do |description, candidate|
      assert_raises(SandboxNetwork::Error, description) { SandboxNetwork.validate_network!(candidate) }
    end
  end

  def test_validate_network_refuses_another_container_on_the_gateway_address
    squatter = { "abc" => { "name" => "pipelines-claude-matt-x", "interfaces" => { "eth0" => { "subnets" => [ { "ipnet" => "10.89.7.2/24", "gateway" => "10.89.7.1" } ] } } } }
    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_network!(network("containers" => squatter)) }

    assert_includes error.message, "10.89.7.2"
  end

  def test_validate_network_allows_the_gateway_itself_on_its_address
    holder = { "abc" => { "name" => "pipelines-sandbox-gateway", "interfaces" => { "eth0" => { "subnets" => [ { "ipnet" => "10.89.7.2/24", "gateway" => "10.89.7.1" } ] } } } }

    SandboxNetwork.validate_network!(network("containers" => holder))
  end

  # gateway ownership and names

  def test_validate_gateway_owner_refuses_an_unlabelled_container
    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_gateway_owner!("Config" => { "Labels" => {} }) }

    assert_includes error.message, "pipelines-sandbox-gateway"
    assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_gateway_owner!("Config" => {}) }
  end

  def test_validate_gateway_owner_accepts_the_labelled_container
    SandboxNetwork.validate_gateway_owner!("Config" => { "Labels" => { "io.pipelines.sandbox.egress" => "gateway" } })
  end

  def test_container_names
    SandboxNetwork.validate_container_name!("pipelines-claude-matt-gh-267-egress-gateway")

    %w[pipelines-sandbox-gateway pipelines-sandbox-x other-name].each do |name|
      assert_raises(SandboxNetwork::Error, name) { SandboxNetwork.validate_container_name!(name) }
    end
  end

  # firewall target

  def test_firewall_target_accepts_root_on_loopback_with_the_machine_port
    %w[127.0.0.1 localhost].each do |host|
      SandboxNetwork.validate_firewall_target!(machines: [ machine ], connection_uri: "ssh://root@#{host}:54321/run/podman/podman.sock", host_os: "darwin25")
    end
  end

  def test_firewall_target_refuses_what_is_not_the_local_rootful_machine
    {
      "non-root user" => { machines: [ machine ], connection_uri: "ssh://core@127.0.0.1:54321/run/podman/podman.sock" },
      "port mismatch" => { machines: [ machine ], connection_uri: "ssh://root@127.0.0.1:2222/run/podman/podman.sock" },
      "remote host" => { machines: [ machine ], connection_uri: "ssh://root@build.example.com:54321/run/podman/podman.sock" },
      "two machines" => { machines: [ machine, machine("Name" => "other", "Port" => 2222) ], connection_uri: "ssh://root@127.0.0.1:54321/run/podman/podman.sock" },
      "no machine" => { machines: [], connection_uri: "ssh://root@127.0.0.1:54321/run/podman/podman.sock" },
      "rootless machine" => { machines: [ machine("Rootful" => false) ], connection_uri: "ssh://root@127.0.0.1:54321/run/podman/podman.sock" }
    }.each do |description, arguments|
      assert_raises(SandboxNetwork::Error, description) do
        SandboxNetwork.validate_firewall_target!(host_os: "darwin25", **arguments)
      end
    end
  end

  def test_firewall_target_refuses_a_non_macos_host
    assert_raises(SandboxNetwork::Error) do
      SandboxNetwork.validate_firewall_target!(machines: [ machine ], connection_uri: "ssh://root@127.0.0.1:54321/x", host_os: "linux-gnu")
    end
  end

  def test_active_connection_prefers_container_host_then_connection_then_default
    connections = [
      { "Name" => "default-root", "URI" => "ssh://root@127.0.0.1:1/a", "Default" => true },
      { "Name" => "named", "URI" => "ssh://root@127.0.0.1:2/b", "Default" => false }
    ]

    assert_equal "ssh://root@127.0.0.1:1/a", SandboxNetwork.active_connection_uri(connections, {})
    assert_equal "ssh://root@127.0.0.1:2/b", SandboxNetwork.active_connection_uri(connections, { "CONTAINER_CONNECTION" => "named" })
    assert_equal "ssh://root@127.0.0.1:3/c", SandboxNetwork.active_connection_uri(connections, { "CONTAINER_CONNECTION" => "named", "CONTAINER_HOST" => "ssh://root@127.0.0.1:3/c" })
  end

  def test_active_connection_refuses_when_no_connection_is_active
    connections = [ { "Name" => "other", "URI" => "ssh://root@127.0.0.1:1/a", "Default" => false } ]

    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.active_connection_uri(connections, {}) }
    assert_match(/No active Podman connection/, error.message)

    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.active_connection_uri(connections, { "CONTAINER_CONNECTION" => "missing" }) }
    assert_includes error.message, "named missing"
  end

  def test_firewall_target_refuses_an_unparsable_connection_uri
    error = assert_raises(SandboxNetwork::Error) do
      SandboxNetwork.validate_firewall_target!(machines: [ machine ], connection_uri: "ssh://root@127.0.0.1:54321/a b", host_os: "darwin25")
    end

    assert_match(/Unparsable/, error.message)
  end

  def test_gateway_address_refuses_an_unusable_subnet
    [
      [ { "subnet" => "not-a-subnet", "gateway" => "not-an-ip" } ],
      [ { "subnet" => "10.89.7.0/24" } ],
      [ { "subnet" => "10.90.0.0/24", "gateway" => "10.89.7.1" } ]
    ].each do |subnets|
      error = assert_raises(SandboxNetwork::Error, subnets.inspect) { SandboxNetwork.gateway_address(network("subnets" => subnets)) }
      assert_includes error.message, "pipelines-sandbox-net"
    end
  end

  def test_validate_ca_refuses_a_certificate_without_basic_constraints
    ca_dir = File.join(@workspace, "bare")
    FileUtils.mkdir_p(ca_dir)
    key = OpenSSL::PKey::EC.generate("prime256v1")
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=bare")
    certificate.public_key = key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    File.write(File.join(ca_dir, "ca-cert.pem"), certificate.to_pem)
    SandboxFixtures.write_secret(File.join(ca_dir, "ca-key.pem"), key.private_to_pem)

    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
    assert_includes error.message, "CA:TRUE"
  end

  def test_validate_ca_wraps_an_unreadable_certificate
    ca_dir = write_ca
    File.write(File.join(ca_dir, "ca-cert.pem"), "not a certificate\n")

    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
    assert_includes error.message, "Unreadable CA"
  end

  def test_validate_ca_refuses_a_world_readable_key_even_with_a_valid_pair
    ca_dir = write_ca
    File.chmod(0o640, File.join(ca_dir, "ca-key.pem"))

    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
    assert_includes error.message, "chmod 600"
  end

  def test_atomic_write_leaves_no_temporary_file_when_it_fails
    target = File.join(@workspace, "missing-dir", "file")

    assert_raises(SystemCallError) { SandboxNetwork.atomic_write(target, "x", 0o600) }
    assert_empty Dir.children(@workspace)
  end

  def test_snapshot_policy_replaces_a_stale_copy_and_keeps_it_readable_by_the_gateway
    dir = File.join(@workspace, "state")
    SandboxNetwork.prepare_state_dir(dir)
    source = File.join(@workspace, "policy.json")
    File.write(source, "one")
    SandboxNetwork.snapshot_policy(dir, source)
    File.write(source, "two")
    SandboxNetwork.snapshot_policy(dir, source)

    assert_equal "two", File.read(File.join(dir, "policy.json"))
    assert_equal 0o644, File.stat(File.join(dir, "policy.json")).mode & 0o777
  end

  def test_proxy_token_keeps_an_existing_value
    dir = File.join(@workspace, "state")
    SandboxNetwork.prepare_state_dir(dir)
    File.write(File.join(dir, "proxy-token"), "fixed\n")

    assert_equal "fixed", SandboxNetwork.proxy_token(dir)
  end

  # CA

  def test_validate_ca_accepts_the_fixture
    SandboxNetwork.validate_ca!(write_ca)
  end

  def test_validate_ca_explains_how_to_create_a_missing_ca
    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(File.join(@workspace, "missing")) }

    assert_includes error.message, "openssl genpkey"
    assert_includes error.message, "basicConstraints=critical,CA:TRUE"
  end

  def test_validate_ca_refuses_a_key_that_others_can_read
    ca_dir = write_ca
    File.chmod(0o644, File.join(ca_dir, "ca-key.pem"))

    assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
  end

  def test_validate_ca_refuses_a_sec1_key
    ca_dir = write_ca
    key, certificate = SandboxFixtures.generate_ca
    File.write(File.join(ca_dir, "ca-cert.pem"), certificate.to_pem)
    SandboxFixtures.write_secret(File.join(ca_dir, "ca-key.pem"), key.to_pem)
    assert_includes File.read(File.join(ca_dir, "ca-key.pem")), "BEGIN EC PRIVATE KEY"

    assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
  end

  def test_validate_ca_refuses_a_certificate_that_does_not_match_the_key
    ca_dir = write_ca
    _, other_certificate = SandboxFixtures.generate_ca
    File.write(File.join(ca_dir, "ca-cert.pem"), other_certificate.to_pem)

    assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
  end

  def test_validate_ca_refuses_a_certificate_that_is_not_a_ca
    ca_dir = File.join(@workspace, "leaf")
    FileUtils.mkdir_p(ca_dir)
    key, certificate = SandboxFixtures.generate_ca(ca: false)
    File.write(File.join(ca_dir, "ca-cert.pem"), certificate.to_pem)
    SandboxFixtures.write_secret(File.join(ca_dir, "ca-key.pem"), key.private_to_pem)

    assert_raises(SandboxNetwork::Error) { SandboxNetwork.validate_ca!(ca_dir) }
  end

  # phantoms

  def test_check_credentials_with_no_credential_capture_checks_nothing_and_stays_quiet
    File.write(File.join(@workspace, "policy.json"), JSON.generate("network" => {}))
    stub = File.join(@workspace, "bin")
    FileUtils.mkdir_p(stub)
    File.write(File.join(stub, "podman"), "#!/bin/bash\necho called >> \"#{@workspace}/podman.log\"\nexit 1\n")
    File.chmod(0o755, File.join(stub, "podman"))
    original = ENV.fetch("PATH")
    ENV["PATH"] = "#{stub}:#{original}"
    _, stderr = capture_io { SandboxNetwork.check_credentials(@workspace) }

    assert_empty stderr
    refute_path_exists File.join(@workspace, "podman.log")
  ensure
    ENV["PATH"] = original
  end

  def test_phantoms_are_the_documented_fixed_values
    assert SandboxNetwork.const_defined?(:PHANTOMS), "SandboxNetwork::PHANTOMS is not defined"
    assert_equal EXPECTED_PHANTOMS, SandboxNetwork::PHANTOMS
  end

  def test_the_policys_credential_environment_variables_are_exactly_the_phantom_names
    policy = JSON.parse(File.read(File.join(GATEWAY_DIR, "policy.json")))
    env_vars = (policy.dig("network", "custom_credentials") || {}).values.map { _1.fetch("env_var") }.uniq.sort

    assert_equal EXPECTED_PHANTOMS.keys.sort, env_vars
    assert SandboxNetwork.const_defined?(:PHANTOMS), "SandboxNetwork::PHANTOMS is not defined"
    assert_equal SandboxNetwork::PHANTOMS.keys.sort, env_vars
  end

  # The names `load-credentials` pushes are the capture commands' last arguments (GH #268).
  def test_the_policys_capture_names_are_exactly_the_phantom_names
    policy = JSON.parse(File.read(File.join(GATEWAY_DIR, "policy.json")))
    names = policy.fetch("credential_capture").values.map { _1.fetch("command").last }.uniq.sort

    assert_equal EXPECTED_PHANTOMS.keys.sort, names
    assert_equal SandboxNetwork::PHANTOMS.keys.sort, names
  end

  # agent arguments and fingerprints

  def test_agent_args_carry_the_network_hardening_and_proxy_environment
    joined = agent_args.join(" ")

    [
      "--network pipelines-sandbox-net", "--dns=127.0.0.1", "--add-host sandbox-gateway:10.89.7.2", "--restart=no",
      "--http-proxy=false", "--cap-drop ALL", "--cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID", "--pids-limit 2048",
      "--security-opt no-new-privileges", "--label io.pipelines.sandbox.egress=gateway",
      *%w[HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy GH_TOKEN].map { "--env #{_1}" },
      "--env NO_PROXY=localhost,127.0.0.1,::1,sandbox-gateway,sandbox-gateway.internal", "--env no_proxy=localhost,127.0.0.1,::1,sandbox-gateway,sandbox-gateway.internal",
      "--env OLLAMA_API_BASE=http://sandbox-gateway.internal:11434/v1", "--add-host sandbox-gateway.internal:10.89.7.2"
    ].each { assert_includes joined, _1 }
  end

  def test_agent_args_pass_each_phantom_by_name_and_never_a_value_or_an_op_variable
    arguments = agent_args
    joined = arguments.join(" ")

    EXPECTED_PHANTOMS.each_key { assert_includes arguments.each_cons(2).to_a, [ "--env", _1 ], _1 }
    EXPECTED_PHANTOMS.each_value { refute_includes joined, _1 }
    refute_match(/(?<![A-Z0-9])OP_/, joined)
  end

  # The credentials live on a root-owned tmpfs that nothing mounts from the host and nothing persists.
  def test_gateway_run_args_have_the_credential_tmpfs
    arguments = SandboxNetwork.gateway_run_args("10.89.7.2", "fingerprint", "/state")
    joined = arguments.join(" ")

    assert_equal "/run/creds", SandboxNetwork::CREDENTIALS_DIR
    assert_includes arguments.each_cons(2).to_a, [ "--tmpfs", "/run/creds:rw,mode=0700,nosuid,nodev,noexec,size=1m" ]
    assert_includes arguments.each_cons(2).to_a, [ "--tmpfs", "/tmp:rw,nosuid,nodev,size=64m" ]
    assert_includes arguments, "--read-only"
    refute(arguments.any? { _1.include?("dst=/run/creds") }, "the credential directory is never a bind mount")
  end

  def test_the_helper_no_longer_reads_an_op_token
    refute_respond_to SandboxNetwork, :read_op_token!
    refute SandboxNetwork.const_defined?(:OP_TOKEN_MOUNT), "OP_TOKEN_MOUNT is still defined"
    refute SandboxNetwork.const_defined?(:CHECK_TIMEOUT), "CHECK_TIMEOUT is still defined"
  end

  def test_agent_args_add_back_only_the_listed_capabilities
    arguments = agent_args
    values = lambda do |flag|
      arguments.each_with_index.flat_map do |argument, index|
        if argument == flag then arguments.fetch(index + 1).split(",")
        elsif argument.start_with?("#{flag}=") then argument.delete_prefix("#{flag}=").split(",")
        else []
        end
      end
    end

    assert_equal %w[ALL], values.call("--cap-drop")
    assert_equal %w[CHOWN DAC_OVERRIDE FOWNER FSETID], values.call("--cap-add").sort
    refute_includes arguments, "--privileged"
  end

  # Without SETUID/SETGID, apt cannot drop to _apt: `apt-get update` fails with
  # "setgroups 0 failed". Each profile image keeps apt running as root instead.
  %w[claude-matt pi].each do |profile|
    define_method("test_#{profile.tr("-", "_")}_image_runs_apt_without_dropping_privileges") do
      containerfile = File.read(File.join(SANDBOX_DIR, "profiles", profile, "Containerfile"))

      assert_match(/APT::Sandbox::User\s+\\?"root\\?";/, containerfile)
      assert_match(%r{/etc/apt/apt\.conf\.d/}, containerfile)
    end
  end

  def test_agent_args_mount_only_the_ca_certificate_and_never_a_secret
    joined = agent_args.join(" ")

    assert_includes joined, "dst=/run/sandbox-ca.crt,ro"
    assert_includes joined, "src=#{@last_ca_dir}/ca-cert.pem"
    refute_includes joined, "ca-key.pem"
    refute_includes joined, "proxy-token"
    refute_includes joined, "github_pat_"
    refute_match(/nono:/, joined)
  end

  def test_agent_fingerprint_follows_the_ca_the_gateway_address_and_the_proxy_token_only
    ca_dir = write_ca
    cert = File.join(ca_dir, "ca-cert.pem")
    first = SandboxNetwork.agent_fingerprint(gateway_ip: "10.89.7.2", ca_cert: cert, proxy_token: "t1")
    assert_match(/\A\h{64}\z/, first)
    assert_equal first, SandboxNetwork.agent_fingerprint(gateway_ip: "10.89.7.2", ca_cert: cert, proxy_token: "t1")
    refute_equal first, SandboxNetwork.agent_fingerprint(gateway_ip: "10.89.8.2", ca_cert: cert, proxy_token: "t1")
    refute_equal first, SandboxNetwork.agent_fingerprint(gateway_ip: "10.89.7.2", ca_cert: cert, proxy_token: "t2")

    File.write(cert, SandboxFixtures.generate_ca.last.to_pem)
    refute_equal first, SandboxNetwork.agent_fingerprint(gateway_ip: "10.89.7.2", ca_cert: cert, proxy_token: "t1")

    assert_equal %i[ca_cert gateway_ip proxy_token], SandboxNetwork.method(:agent_fingerprint).parameters.map(&:last).sort
  end

  def test_gateway_fingerprint_follows_the_helper_the_gateway_files_the_policy_the_ca_and_the_proxy_token
    sandbox_dir = File.join(@workspace, "sandbox")
    cert = File.join(write_ca, "ca-cert.pem")
    {
      "bin/sandbox-network" => "#!/bin/bash\n", "bin/sandbox_network.rb" => "# helper\n",
      "gateway/Containerfile" => "FROM scratch\n", "gateway/entrypoint.sh" => "#!/bin/bash\n",
      "gateway/policy.json" => "{}\n", "gateway/cred-store.sh" => "#!/bin/bash\n", "gateway/cred-read.sh" => "#!/bin/bash\n"
    }.each do |relative, contents|
      FileUtils.mkdir_p(File.dirname(File.join(sandbox_dir, relative)))
      File.write(File.join(sandbox_dir, relative), contents)
    end
    fingerprint = ->(proxy_token: "t1") do
      SandboxNetwork.gateway_fingerprint(sandbox_dir: sandbox_dir, ca_cert: cert, proxy_token: proxy_token)
    end
    baseline = fingerprint.call
    assert_match(/\A\h{64}\z/, baseline)

    %w[bin/sandbox_network.rb bin/sandbox-network gateway/Containerfile gateway/entrypoint.sh gateway/policy.json
       gateway/cred-store.sh gateway/cred-read.sh].each do |relative|
      path = File.join(sandbox_dir, relative)
      original = File.read(path)
      File.write(path, "#{original}# changed\n")
      refute_equal baseline, fingerprint.call, relative
      File.write(path, original)
    end

    assert_equal baseline, fingerprint.call
    refute_equal baseline, fingerprint.call(proxy_token: "t2")
    File.write(cert, SandboxFixtures.generate_ca.last.to_pem)
    refute_equal baseline, fingerprint.call
    assert_equal %i[ca_cert proxy_token sandbox_dir], SandboxNetwork.method(:gateway_fingerprint).parameters.map(&:last).sort
  end

  # credential selection (GH #268, D5): pure functions, no stubs.

  SELECTED = %w[GH_TOKEN OPENAI_API_KEY MISTRAL_API_KEY].freeze

  def test_select_credentials_keeps_one_secret_per_capture_name_and_drops_everything_else_silently
    secrets = op_secrets("GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => "test-a",
                         "RAILS_MASTER_KEY" => "test-rails-key", "YAHOO_API_KEY" => "test-yahoo")
    batch, warnings = SandboxNetwork.select_credentials(secrets, SELECTED)

    assert_equal({ "GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => "test-a" }, batch.to_h)
    assert_empty warnings
  end

  def test_select_credentials_warns_about_a_missing_name_and_keeps_the_others
    batch, warnings = SandboxNetwork.select_credentials(op_secrets("GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "sk-test-a"), SELECTED)

    assert_equal %w[GH_TOKEN OPENAI_API_KEY], batch.to_h.keys.sort
    assert_equal 1, warnings.size
    assert_includes warnings.first, "MISTRAL_API_KEY"
  end

  def test_select_credentials_skips_a_duplicated_name_entirely_and_warns
    secrets = op_secrets("OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => "test-a") +
              op_secrets("GH_TOKEN" => "github_pat_test_first") + op_secrets("GH_TOKEN" => "github_pat_test_second")
    batch, warnings = SandboxNetwork.select_credentials(secrets, SELECTED)

    assert_equal %w[MISTRAL_API_KEY OPENAI_API_KEY], batch.to_h.keys.sort
    assert_includes warnings.join("\n"), "GH_TOKEN"
    assert_no_value warnings, "github_pat_test_first", "github_pat_test_second"
  end

  def test_select_credentials_ignores_a_duplicate_of_a_name_it_does_not_select
    secrets = op_secrets("GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => "test-a") +
              op_secrets("RAILS_MASTER_KEY" => "one") + op_secrets("RAILS_MASTER_KEY" => "two")
    batch, warnings = SandboxNetwork.select_credentials(secrets, SELECTED)

    assert_equal SELECTED.sort, batch.to_h.keys.sort
    assert_empty warnings
  end

  def test_select_credentials_skips_an_empty_value_and_warns
    batch, warnings = SandboxNetwork.select_credentials(
      op_secrets("GH_TOKEN" => "", "OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => "test-a"), SELECTED
    )

    assert_equal %w[MISTRAL_API_KEY OPENAI_API_KEY], batch.to_h.keys.sort
    assert_includes warnings.join("\n"), "GH_TOKEN"
  end

  def test_select_credentials_accepts_exactly_8_kib_and_skips_one_byte_more
    exact = "a" * 8192
    multibyte = "\u00e9" * 4097 # 4097 characters, 8194 bytes
    batch, warnings = SandboxNetwork.select_credentials(
      op_secrets("GH_TOKEN" => exact, "OPENAI_API_KEY" => "a" * 8193, "MISTRAL_API_KEY" => multibyte), SELECTED
    )

    assert_equal({ "GH_TOKEN" => exact }, batch.to_h)
    assert_equal 2, warnings.size
    assert_includes warnings.join("\n"), "OPENAI_API_KEY"
    assert_includes warnings.join("\n"), "MISTRAL_API_KEY"
    assert_no_value warnings, "a" * 50, multibyte
  end

  def test_select_credentials_with_nothing_to_select_returns_an_empty_batch_and_one_warning_per_name
    batch, warnings = SandboxNetwork.select_credentials(op_secrets("RAILS_MASTER_KEY" => "test-rails-key"), SELECTED)

    assert_empty batch.to_h
    assert_equal SELECTED.size, warnings.size
    SELECTED.each { |name| assert(warnings.any? { _1.include?(name) }, name) }
    assert_no_value warnings, "test-rails-key"
  end

  # Critique 5: parse_secrets checks the shape of the list; a value may be null or any type until it is selected.
  def test_parse_secrets_accepts_a_null_or_non_string_value
    list = [ { "name" => "OTHER", "value" => nil }, { "name" => "NUM", "value" => 42 }, { "name" => "GH_TOKEN", "value" => "github_pat_test_a" } ]

    assert_equal list, SandboxNetwork.parse_secrets(JSON.generate(list), "pipelines")
  end

  def test_select_credentials_ignores_an_unselected_entry_whose_value_is_null_or_not_text
    secrets = op_secrets("GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => "test-a", "OTHER" => nil, "NUM" => 42)
    batch, warnings = SandboxNetwork.select_credentials(secrets, SELECTED)

    assert_equal SELECTED.sort, batch.to_h.keys.sort
    assert_empty warnings
  end

  def test_select_credentials_skips_a_null_or_non_string_value_and_warns
    [ nil, 42, [ "x" ], { "a" => 1 } ].each do |bad|
      batch, warnings = SandboxNetwork.select_credentials(
        op_secrets("GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "sk-test-a", "MISTRAL_API_KEY" => bad), SELECTED
      )

      assert_equal %w[GH_TOKEN OPENAI_API_KEY], batch.to_h.keys.sort, bad.inspect
      assert_equal 1, warnings.size, bad.inspect
      assert_match(/MISTRAL_API_KEY .*(is empty|is not text)/, warnings.first, bad.inspect)
    end
  end

  # Critique 6: CR, LF and NUL would corrupt the credential file's framing.
  def test_select_credentials_skips_a_value_with_cr_lf_or_nul_and_never_shows_it
    { "cr" => "sk-test-a\rb", "lf" => "sk-test-a\nb", "nul" => "sk-test-a\0b", "trailing lf" => "sk-test-a\n" }.each do |label, bad|
      batch, warnings = SandboxNetwork.select_credentials(
        op_secrets("GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => bad, "MISTRAL_API_KEY" => "test-a"), SELECTED
      )

      assert_equal %w[GH_TOKEN MISTRAL_API_KEY], batch.to_h.keys.sort, label
      assert_equal 1, warnings.size, label
      assert_includes warnings.first, "OPENAI_API_KEY", label
      assert_no_value warnings, "sk-test-a"
    end
  end

  def test_store_input_is_one_base64_line_per_credential_then_an_end_trailer_with_the_count
    input = SandboxNetwork.store_input({ "GH_TOKEN" => "github_pat_test_a", "OPENAI_API_KEY" => "line1\nline2 \u00e9\n" })

    assert input.end_with?("\n")
    assert_equal [ "GH_TOKEN #{Base64.strict_encode64("github_pat_test_a")}",
                   "OPENAI_API_KEY #{Base64.strict_encode64("line1\nline2 \u00e9\n")}", "END 2" ], input.lines(chomp: true)
    refute_includes input, "github_pat_test_a"
  end

  # parse_secrets: any shape other than a list of {name: String, ...} is unreadable, and no message quotes the input.
  def test_parse_secrets_returns_a_well_formed_list_and_accepts_an_empty_one
    list = [ { "name" => "GH_TOKEN", "value" => "github_pat_test_a", "concealed" => true } ]

    assert_equal list, SandboxNetwork.parse_secrets(JSON.generate(list), "pipelines")
    assert_empty SandboxNetwork.parse_secrets("[]", "pipelines")
  end

  def test_parse_secrets_refuses_every_other_shape_without_quoting_it
    sentinel = "SENTINEL-PARSE-9f1c"
    [
      "[1]", "[null]", %([["#{sentinel}"]]), %(["#{sentinel}"]), %([{"name": 7, "value": "#{sentinel}"}]),
      %([{"name": null, "value": "#{sentinel}"}]),
      %([{"value": "#{sentinel}"}]), "{}", %({"name": "GH_TOKEN", "value": "#{sentinel}"}), %("#{sentinel}"), "5", "null",
      "[{\"name\": \"GH_TOKEN\", \"value\": \"#{sentinel}\"", "", sentinel
    ].each do |raw|
      error = assert_raises(SandboxNetwork::Error, raw) { SandboxNetwork.parse_secrets(raw, "pipelines") }

      assert_equal "op returned unreadable output for pipelines", error.message, raw
    end
  end

  # state directory

  def test_prepare_state_dir_creates_a_private_directory
    dir = File.join(@workspace, "state")
    SandboxNetwork.prepare_state_dir(dir)

    assert_equal 0o700, File.stat(dir).mode & 0o777
  end

  def test_prepare_state_dir_refuses_a_wider_directory
    dir = File.join(@workspace, "state")
    FileUtils.mkdir_p(dir)
    File.chmod(0o755, dir)

    assert_raises(SandboxNetwork::Error) { SandboxNetwork.prepare_state_dir(dir) }
  end

  def test_proxy_token_is_generated_once_with_mode_600
    dir = File.join(@workspace, "state")
    SandboxNetwork.prepare_state_dir(dir)
    token = SandboxNetwork.proxy_token(dir)

    assert_match(/\A\h{64}\z/, token)
    assert_equal token, SandboxNetwork.proxy_token(dir)
    assert_equal token, File.read(File.join(dir, "proxy-token")).strip
    assert_equal 0o600, File.stat(File.join(dir, "proxy-token")).mode & 0o777
  end

  def test_snapshot_policy_copies_the_source_atomically
    dir = File.join(@workspace, "state")
    SandboxNetwork.prepare_state_dir(dir)
    source = File.join(@workspace, "policy.json")
    File.write(source, %({"meta":{"name":"x"}}\n))

    snapshot = SandboxNetwork.snapshot_policy(dir, source)

    assert_equal File.join(dir, "policy.json"), snapshot
    assert_equal File.read(source), File.read(snapshot)
    assert_equal [ "policy.json" ], Dir.children(dir)
  end

  private

  def network(overrides = {})
    {
      "name" => "pipelines-sandbox-net", "network_interface" => "podman7", "internal" => false, "dns_enabled" => false,
      "subnets" => [ { "subnet" => "10.89.7.0/24", "gateway" => "10.89.7.1" } ],
      "labels" => { "io.pipelines.sandbox.network" => "shared" }, "options" => { "metric" => "200" }, "containers" => {}
    }.merge(overrides)
  end

  def machine(overrides = {})
    { "Name" => "podman-machine-default", "Rootful" => true, "Port" => 54_321 }.merge(overrides)
  end

  def write_ca
    ca_dir = File.join(@workspace, "ca-#{rand(1_000_000)}")
    FileUtils.mkdir_p(ca_dir)
    SandboxFixtures.write_ca(ca_dir)
    @last_ca_dir = ca_dir
  end

  # What `op environment secret list --format=json` returns, one entry per pair.
  def op_secrets(pairs)
    pairs.map { |name, value| { "name" => name, "value" => value, "concealed" => true } }
  end

  def assert_no_value(texts, *values)
    values.each { |value| refute_includes Array(texts).join("\n"), value }
  end

  def agent_args
    SandboxNetwork.agent_args(gateway_ip: "10.89.7.2", ca_cert: File.join(@last_ca_dir || write_ca, "ca-cert.pem"))
  end
end

class SandboxNetworkCliTest < Minitest::Test
  include HelperRequired

  HELPER = File.join(SANDBOX_DIR, "bin", "sandbox-network")
  GATEWAY = "pipelines-sandbox-gateway".freeze
  AGENT = "pipelines-claude-matt-gh-267".freeze
  EXPECTED_PHANTOM_VALUES = {
    "GH_TOKEN" => "github_pat_sandbox_phantom", "OPENAI_API_KEY" => "sk-sandbox-phantom", "MISTRAL_API_KEY" => "sandbox-phantom"
  }.freeze
  # Fake values only. The Environment holds the gateway's three credentials plus secrets that must never travel.
  GATEWAY_VALUES = {
    "GH_TOKEN" => "github_pat_test_gateway_value", "OPENAI_API_KEY" => "sk-test-gateway-openai", "MISTRAL_API_KEY" => "test-gateway-mistral"
  }.freeze
  RAILS_VALUE = "test-rails-master-key-value".freeze
  YAHOO_VALUE = "test-yahoo-api-key".freeze
  ENVIRONMENT_SECRETS = GATEWAY_VALUES.merge("RAILS_MASTER_KEY" => RAILS_VALUE, "YAHOO_API_KEY" => YAHOO_VALUE).freeze

  def setup
    super
    @workspace = Dir.mktmpdir("sandbox-network-cli")
    @home = File.join(@workspace, "home")
    @state = SandboxFixtures.install(@home)
    @podman_state = File.join(@workspace, "podman-state")
    @log = File.join(@workspace, "podman.log")
    @nft_log = File.join(@workspace, "nft.log")
    @env_log = File.join(@workspace, "podman-env.log")
    @stdin_log = File.join(@workspace, "podman-stdin.log")
    @op_log = File.join(@workspace, "op.log")
    @podman_op_env_log = File.join(@workspace, "podman-op-env.log")
  end

  def teardown
    FileUtils.remove_entry(@workspace) if @workspace
  end

  def test_ensure_on_a_healthy_gateway_only_reconciles_the_firewall
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    assert_empty(calls.grep(/\A(?:container )?(?:rm|run|build|start)\b/))
    assert_equal SandboxNetwork.ruleset("podman7"), File.read(@nft_log)
  end

  def test_ensure_creates_the_state_directory_assets
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    assert_match(/\A\h{64}\n?\z/, File.read(File.join(@state, "proxy-token")))
    assert_equal File.read(File.join(SANDBOX_DIR, "gateway", "policy.json")), File.read(File.join(@state, "policy.json"))
  end

  def test_ensure_builds_and_starts_an_absent_gateway
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent", "STUB_PODMAN_IMAGE_MISSING" => "true")
    run = calls.find { _1.match?(/\Arun --detach\b/) }
    fingerprint = gateway_fingerprint

    assert status.success?, stderr
    assert run, "expected podman run --detach, got #{calls}"
    assert_operator calls.index { _1.start_with?("network ") }, :<, calls.index { _1.start_with?("build ") }
    assert_operator calls.index { _1.start_with?("build ") }, :<, calls.index(run)
    [
      "--name #{GATEWAY}", "--read-only", "--cap-drop ALL", "--security-opt no-new-privileges",
      "--sysctl net.ipv4.ip_forward=0", "--network pipelines-sandbox-net:ip=10.89.7.2", "--http-proxy=false",
      "io.pipelines.sandbox.egress=gateway", "io.pipelines.sandbox.gateway-config=#{fingerprint}",
      "localhost/pipelines-sandbox-gateway:#{fingerprint}"
    ].each { assert_includes run, _1 }
    assert_match(%r{src=\S+/ca/ca-key\.pem,dst=/run/ca/ca-key\.pem,ro}, run)
    assert_match(%r{src=\S+/ca/ca-cert\.pem,dst=/run/ca/ca-cert\.pem,ro}, run)
    assert_match(%r{src=\S+/proxy-token,dst=/run/gateway/token,ro}, run)
    assert_match(%r{src=\S+/policy\.json,dst=/run/gateway/policy\.json,ro}, run)
    assert_includes run, "--tmpfs /run/creds:rw,mode=0700,nosuid,nodev,noexec,size=1m"
    refute_includes run, File.read(File.join(@state, "proxy-token")).strip
  end

  # `ensure` reconciles; it never pushes or reads a credential. A started or recreated gateway holds nothing
  # until the next push, and says so.
  def test_ensure_never_calls_the_credential_scripts
    [ { "STUB_PODMAN_GATEWAY" => "absent" }, { "STUB_PODMAN_GATEWAY" => "exited" }, { "STUB_GATEWAY_FINGERPRINT" => "stale" }, {} ].each do |extra|
      FileUtils.rm_rf([ @podman_state, @log ])
      _, stderr, status = run_cli("ensure", **extra)

      assert status.success?, "#{extra}: #{stderr}"
      assert_empty calls.grep(/gateway-cred-/), extra.inspect
      assert_empty(calls.grep(/\Aexec -i/), extra.inspect)
    end
  end

  def test_ensure_warns_when_it_creates_starts_or_replaces_the_gateway
    {
      "creates" => { "STUB_PODMAN_GATEWAY" => "absent" },
      "starts" => { "STUB_PODMAN_GATEWAY" => "exited" },
      "replaces" => { "STUB_GATEWAY_FINGERPRINT" => "stale" }
    }.each do |description, extra|
      FileUtils.rm_rf(@podman_state)
      _, stderr, status = run_cli("ensure", **extra)

      assert status.success?, "#{description}: #{stderr}"
      assert_includes stderr, "the gateway holds no credentials", description
      assert_includes stderr, "sandbox-network load-credentials", description
      assert_includes stderr, "attach-worktree", description
    end
  end

  def test_ensure_stays_quiet_about_credentials_on_a_running_unchanged_gateway
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    refute_includes stderr, "holds no credentials"
  end

  def test_run_agent_warns_when_it_starts_the_gateway_and_not_when_it_is_running
    _, stderr, status = run_cli("run-agent", AGENT, "image", "STUB_PODMAN_GATEWAY" => "absent")

    assert status.success?, stderr
    assert_includes stderr, "the gateway holds no credentials"
    assert_empty calls.grep(/gateway-cred-/)

    File.delete(@log)
    _, stderr, status = run_cli("run-agent", AGENT, "image")

    assert status.success?, stderr
    refute_includes stderr, "holds no credentials"
  end

  def test_ensure_all_returns_the_network_and_whether_it_started_the_gateway
    environment = cli_environment("STUB_PODMAN_GATEWAY" => "absent")
    created = with_environment(environment) { SandboxNetwork.ensure_all(@state) }
    FileUtils.rm_rf(@podman_state)
    running = with_environment(cli_environment) { SandboxNetwork.ensure_all(@state) }

    assert_kind_of Array, created
    assert_equal 2, created.size
    assert_equal "pipelines-sandbox-net", created.first.fetch("name")
    assert_same true, created.last
    assert_equal "pipelines-sandbox-net", running.first.fetch("name")
    assert_same false, running.last
  end

  # ---- load-credentials (GH #268, R3): 1Password is read on the host and pushed to the gateway

  def test_load_credentials_reads_the_pipelines_environment_by_default
    _, stderr, status = run_cli("load-credentials")

    assert status.success?, stderr
    assert_equal [ %w[environment secret list pipelines --reveal --format=json] ], op_calls.map { _1.fetch("argv") }
  end

  def test_load_credentials_reads_the_environment_named_by_sandbox_op_environment
    _, stderr, status = run_cli("load-credentials", "SANDBOX_OP_ENVIRONMENT" => "pipelines-dev",
                                                    "STUB_OP_ENVIRONMENTS" => JSON.generate("pipelines-dev" => ENVIRONMENT_SECRETS))

    assert status.success?, stderr
    assert_equal [ %w[environment secret list pipelines-dev --reveal --format=json] ], op_calls.map { _1.fetch("argv") }
    assert_equal GATEWAY_VALUES, pushed_values
  end

  def test_load_credentials_pushes_exactly_the_three_values_in_one_exec_after_the_firewall
    stdout, stderr, status = run_cli("load-credentials")
    stores = calls.grep(/\Aexec -i #{GATEWAY} gateway-cred-store\b/)
    firewall = calls.index { _1.match?(/\Amachine ssh\b.*\bnft -f -\z/) }

    assert status.success?, stderr
    assert_equal [ "exec -i #{GATEWAY} gateway-cred-store GH_TOKEN MISTRAL_API_KEY OPENAI_API_KEY" ], stores
    assert firewall, "expected the firewall to be applied, got #{calls}"
    assert_operator firewall, :<, calls.index(stores.first)
    assert_equal GATEWAY_VALUES, pushed_values
    assert_equal "END 3", stdin_lines.last, "the batch ends with the count trailer"
    assert_equal 4, stdin_lines.size
    refute_includes stdout, "holds no credentials"
  end

  # The gateway's other secrets never travel: only the three capture names are selected.
  def test_load_credentials_sends_no_other_environment_secret
    _, stderr, status = run_cli("load-credentials")
    stdin = File.exist?(@stdin_log) ? File.read(@stdin_log) : ""

    assert status.success?, stderr
    refute_empty stdin, "nothing was pushed"

    [ RAILS_VALUE, YAHOO_VALUE ].each do |value|
      refute_includes stdin, value
      refute_includes stdin, Base64.strict_encode64(value)
    end
  end

  def test_load_credentials_prints_no_value_and_passes_none_through_argv_stdout_or_stderr
    stdout, stderr, status = run_cli("load-credentials")

    assert status.success?, stderr
    ENVIRONMENT_SECRETS.each_value do |value|
      [ value, Base64.strict_encode64(value) ].each do |form|
        refute_includes calls.join("\n"), form
        refute_includes stdout, form
        refute_includes stderr, form
        refute_includes File.read(@op_log), form
      end
    end
  end

  # R2: the read comes first, so a signed-out op leaves the machine exactly as it was.
  def test_a_failed_op_read_touches_nothing_and_asks_for_a_sign_in
    stdout, stderr, status = run_cli("load-credentials", "STUB_OP_FAILURE" => "true")

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_includes stderr, 'eval "$(op signin)"'
    assert_empty calls, "podman ran before the read: #{calls}"
    assert_untouched_state
  end

  # Critique 4: a failed read also points at the Environment itself.
  def test_a_failed_op_read_says_to_check_that_the_environment_exists
    _, stderr, status = run_cli("load-credentials", "STUB_OP_FAILURE" => "true", "SANDBOX_OP_ENVIRONMENT" => "pipelines-dev")

    assert_equal 1, status.exitstatus
    assert_includes stderr, 'eval "$(op signin)"'
    assert_match(/1Password Environment pipelines-dev exists/, stderr)
  end

  # Critique 5: a null value in an unselected secret is no reason to refuse the whole list.
  def test_a_null_value_in_an_unselected_secret_neither_blocks_nor_warns
    raw = raw_list(GATEWAY_VALUES) + [ { "name" => "OTHER", "value" => nil, "concealed" => true } ]
    stdout, stderr, status = run_cli("load-credentials", "STUB_OP_RAW_OUTPUT" => JSON.generate(raw))

    assert status.success?, stderr
    assert_equal GATEWAY_VALUES, pushed_values
    refute_includes stdout + stderr, "OTHER"
    refute_includes stderr, "warning"
  end

  def test_a_null_value_for_a_selected_name_warns_and_the_other_two_are_pushed
    raw = raw_list(GATEWAY_VALUES.merge("MISTRAL_API_KEY" => nil))
    _, stderr, status = run_cli("load-credentials", "STUB_OP_RAW_OUTPUT" => JSON.generate(raw))

    assert status.success?, stderr
    assert_includes stderr, "MISTRAL_API_KEY"
    assert_equal GATEWAY_VALUES.except("MISTRAL_API_KEY"), pushed_values
    assert_equal "END 2", stdin_lines.last
  end

  # Critique 6
  def test_a_value_with_a_line_break_or_nul_is_warned_about_and_not_pushed
    [ "sk-test-bad\nline", "sk-test-bad\rline", "sk-test-bad\0line" ].each do |bad|
      [ @log, @stdin_log ].each { FileUtils.rm_f(_1) }
      stdout, stderr, status = run_cli("load-credentials", "STUB_OP_RAW_OUTPUT" => JSON.generate(raw_list(GATEWAY_VALUES.merge("OPENAI_API_KEY" => bad))))

      assert status.success?, "#{bad.inspect}: #{stderr}"
      assert_includes stderr, "OPENAI_API_KEY", bad.inspect
      assert_equal GATEWAY_VALUES.except("OPENAI_API_KEY"), pushed_values, bad.inspect
      refute_includes stdout + stderr, "sk-test-bad"
    end
  end

  def test_load_credentials_without_the_op_binary_says_so_and_touches_nothing
    _, stderr, status = run_cli("load-credentials", "PATH" => path_without_op)

    assert_equal 1, status.exitstatus
    assert_includes stderr, "op is not installed"
    assert_empty calls
    assert_untouched_state
  end

  # Architect #1: the json gem quotes the bad input in its messages, and main prints error.message.
  def test_unreadable_op_output_exits_1_without_printing_any_of_it
    sentinel = "SENTINEL-SECRET-VALUE-9f1c"
    [
      %({"name": "GH_TOKEN", "value": "#{sentinel}"),
      %("#{sentinel}"),
      %({"name": "GH_TOKEN", "value": "#{sentinel}"}),
      %([{"name": "GH_TOKEN", "value": "#{sentinel}"}, "#{sentinel}"]),
      %([{"#{sentinel}": 1}]),
      "#{sentinel} is not json"
    ].each do |raw|
      File.delete(@log) if File.exist?(@log)
      stdout, stderr, status = run_cli("load-credentials", "STUB_OP_RAW_OUTPUT" => raw)

      assert_equal 1, status.exitstatus, raw
      assert_includes stderr, "op returned unreadable output", raw
      refute_includes stdout + stderr, sentinel, raw
      assert_empty calls, "podman ran after unreadable output: #{raw}"
    end
  end

  def test_a_missing_name_warns_and_the_other_two_are_still_pushed
    secrets = ENVIRONMENT_SECRETS.except("MISTRAL_API_KEY")
    _, stderr, status = run_cli("load-credentials", "STUB_OP_ENVIRONMENTS" => environments(secrets))

    assert status.success?, stderr
    assert_includes stderr, "MISTRAL_API_KEY"
    assert_equal GATEWAY_VALUES.except("MISTRAL_API_KEY"), pushed_values
    assert_equal "END 2", stdin_lines.last
    GATEWAY_VALUES.each_value { refute_includes stderr, _1 }
  end

  def test_a_duplicated_empty_or_oversized_secret_warns_naming_it_and_is_not_pushed
    big = "b" * 9216
    cases = {
      "GH_TOKEN" => ->(secrets) { raw_list(secrets) + [ { "name" => "GH_TOKEN", "value" => "github_pat_test_second" } ] },
      "OPENAI_API_KEY" => ->(secrets) { raw_list(secrets.merge("OPENAI_API_KEY" => "")) },
      "MISTRAL_API_KEY" => ->(secrets) { raw_list(secrets.merge("MISTRAL_API_KEY" => big)) }
    }
    cases.each do |name, build|
      [ @log, @stdin_log ].each { FileUtils.rm_f(_1) }
      stdout, stderr, status = run_cli("load-credentials", "STUB_OP_RAW_OUTPUT" => JSON.generate(build.call(ENVIRONMENT_SECRETS)))

      assert status.success?, "#{name}: #{stderr}"
      assert_includes stderr, name
      assert_equal GATEWAY_VALUES.except(name), pushed_values, name
      refute_includes stdout + stderr, big
      refute_includes stdout + stderr, "github_pat_test_second"
      GATEWAY_VALUES.each_value { refute_includes stdout + stderr, _1 }
    end
  end

  def test_an_environment_without_the_three_names_pushes_nothing_and_warns_about_each
    _, stderr, status = run_cli("load-credentials", "STUB_OP_ENVIRONMENTS" => environments({ "RAILS_MASTER_KEY" => RAILS_VALUE }))

    assert status.success?, stderr
    assert_empty calls.grep(/\Aexec -i/)
    GATEWAY_VALUES.each_key { assert_includes stderr, _1 }
    refute_includes stderr, RAILS_VALUE
  end

  # One --check per capture entry, after the push; the arguments come from the policy snapshot.
  def test_load_credentials_checks_every_capture_entry_after_the_push
    _, stderr, status = run_cli("load-credentials")
    store = calls.index { _1.start_with?("exec -i") }

    assert status.success?, stderr
    assert_equal expected_checks, credential_checks
    assert_equal 4, credential_checks.size
    assert store, "expected a push, got #{calls}"
    assert_operator store, :<, calls.index(calls.grep(/gateway-cred-read --check/).first)
    refute_match(/warn/i, stderr)
  end

  def test_load_credentials_checks_run_without_a_timeout_wrapper
    _, stderr, status = run_cli("load-credentials")

    assert status.success?, stderr
    refute_empty credential_checks
    credential_checks.each { assert_match(/\Aexec #{GATEWAY} gateway-cred-read --check /, _1) }
    assert_empty calls.grep(/\btimeout\b/)
  end

  def test_load_credentials_only_warns_when_a_credential_check_fails
    wrapper = podman_wrapper(<<~BASH)
      case "$*" in
        "exec #{GATEWAY} gateway-cred-read --check"*" OPENAI_API_KEY") exit 1 ;;
      esac
    BASH
    _, stderr, status = run_cli("load-credentials", "PATH" => "#{wrapper}:#{STUB_BIN}:#{ENV.fetch("PATH")}")

    assert status.success?, stderr
    assert_match(/warn/i, stderr)
    assert_match(/openai/i, stderr)
    refute_match(/mistral/i, stderr)
    assert_includes stderr, "sandbox-network load-credentials"
    assert_equal expected_checks, credential_checks, "every credential is still checked"
  end

  # The firewall must be in place before anything else runs in the gateway.
  def test_load_credentials_applies_the_firewall_before_pushing_or_checking
    _, stderr, status = run_cli("load-credentials", "STUB_PODMAN_GATEWAY" => "absent")
    firewall = calls.index { _1.match?(/\Amachine ssh\b.*\bnft -f -\z/) }

    assert status.success?, stderr
    assert firewall, "expected the firewall to be applied, got #{calls}"
    assert_operator firewall, :<, calls.index { _1.start_with?("exec -i") }
    assert_operator firewall, :<, calls.index { _1.include?("gateway-cred-read --check") }
  end

  def test_load_credentials_builds_a_missing_gateway_and_does_not_warn_that_it_holds_nothing
    _, stderr, status = run_cli("load-credentials", "STUB_PODMAN_GATEWAY" => "absent")

    assert status.success?, stderr
    assert(calls.any? { _1.start_with?("run --detach") }, calls.inspect)
    refute_includes stderr, "holds no credentials"
    assert_equal GATEWAY_VALUES, pushed_values
    assert_empty stderr.lines.grep(/warn/i)
  end

  def test_a_failing_store_exits_1_with_the_names_only_message_and_checks_nothing
    stdout, stderr, status = run_cli("load-credentials", "STUB_PODMAN_STORE_FAILURE" => "true")

    assert_equal 1, status.exitstatus
    assert_includes stderr, "gateway-cred-store: refused GH_TOKEN"
    ENVIRONMENT_SECRETS.each_value { refute_includes stdout + stderr, _1 }
    assert_empty calls.grep(/gateway-cred-read/), "nothing is checked after a failed push"
  end

  # Architect #8: the stub store, like the real one, refuses a batch without its trailer; the helper sends it.
  def test_the_batch_is_framed_and_the_store_accepts_it
    _, stderr, status = run_cli("load-credentials")

    assert status.success?, stderr
    assert_match(/\AEND [0-9]+\z/, stdin_lines.last)
    assert_equal stdin_lines.size - 1, stdin_lines.last.split.last.to_i
    assert_path_exists File.join(@podman_state, "credentials", "GH_TOKEN")
  end

  # Empty SANDBOX_OP_ENVIRONMENT (R6): no read, no push; ensure and the checks only.
  def test_an_empty_sandbox_op_environment_runs_ensure_and_the_checks_without_calling_op
    run_cli("load-credentials")
    [ @log, @stdin_log, @op_log ].each { FileUtils.rm_f(_1) }
    _, stderr, status = run_cli("load-credentials", "SANDBOX_OP_ENVIRONMENT" => "")

    assert status.success?, stderr
    refute_path_exists @op_log, "op was called"
    assert(calls.any? { _1.start_with?("machine ssh") }, "ensure did not run: #{calls}")
    assert_empty calls.grep(/\Aexec -i/)
    assert_equal expected_checks, credential_checks
    refute_match(/warn/i, stderr, "a gateway holding all three values earlier has nothing to warn about")
  end

  def test_an_empty_sandbox_op_environment_warns_only_about_the_credentials_the_gateway_lacks
    run_cli("load-credentials", "STUB_OP_ENVIRONMENTS" => environments(ENVIRONMENT_SECRETS.except("GH_TOKEN")))
    [ @log, @op_log ].each { FileUtils.rm_f(_1) }
    _, stderr, status = run_cli("load-credentials", "SANDBOX_OP_ENVIRONMENT" => "")

    assert status.success?, stderr
    assert_match(/GH_TOKEN|github/i, stderr)
    refute_match(/openai|mistral/i, stderr)
    refute_path_exists @op_log
  end

  # The caller's session reaches op and nothing else: every podman call drops OP_*.
  def test_load_credentials_hands_op_the_callers_session_and_podman_none
    _, stderr, status = run_cli("load-credentials", "OP_SESSION_stub" => "session-sentinel", "OP_SERVICE_ACCOUNT_TOKEN" => "ops_test_sentinel")

    assert status.success?, stderr
    assert_equal %w[OP_SERVICE_ACCOUNT_TOKEN OP_SESSION_stub], op_calls.first.fetch("op_env").sort
    assert_equal [], File.readlines(@podman_op_env_log, chomp: true), "podman saw OP_* variables"
    refute_includes calls.join("\n"), "session-sentinel"
  end

  def test_ensure_hands_podman_no_op_variables
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent", "OP_SESSION_stub" => "session-sentinel")

    assert status.success?, stderr
    assert_operator calls.size, :>, 3
    assert_equal [], File.readlines(@podman_op_env_log, chomp: true), "podman saw OP_* variables"
  end

  # No agent is touched: load-credentials never runs, stops, removes or restarts anything but the gateway's own exec.
  def test_load_credentials_touches_no_agent
    _, stderr, status = run_cli("load-credentials")

    assert status.success?, stderr
    assert_empty calls.grep(/\A(?:container )?(?:run|stop|rm|start|restart|kill|attach)\b/)
    assert_empty calls.grep(/#{AGENT}|pipelines-claude/)
  end

  # tmpfs semantics: a started gateway holds nothing until the next push.
  def test_a_restarted_gateway_fails_every_check_until_the_next_push
    run_cli("load-credentials")
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "exited")
    assert status.success?, stderr
    [ @log, @op_log ].each { FileUtils.rm_f(_1) }
    _, stderr, status = run_cli("load-credentials", "SANDBOX_OP_ENVIRONMENT" => "")

    assert status.success?, stderr
    assert_match(/GH_TOKEN|github/i, stderr)
    assert_match(/OPENAI_API_KEY|openai/i, stderr)
    assert_match(/MISTRAL_API_KEY|mistral/i, stderr)
  end

  def test_ensure_warns_about_a_leftover_gh_token_and_never_hands_it_to_podman
    SandboxFixtures.write_secret(File.join(@state, "gh-token"), "github_pat_real\n")
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    assert_match(/warn/i, stderr)
    assert_includes stderr, "gh-token"
    refute_includes calls.join("\n"), "github_pat_real"
    refute_includes stderr, "github_pat_real"
  end

  def test_ensure_does_not_mention_gh_token_when_there_is_none
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    refute_includes stderr, "gh-token"
  end

  def test_ensure_replaces_a_gateway_with_a_stale_fingerprint
    _, stderr, status = run_cli("ensure", "STUB_GATEWAY_FINGERPRINT" => "stale")
    removal = calls.index { _1.match?(/rm --force\b.*#{GATEWAY}/) }
    run = calls.index { _1.match?(/\Arun --detach\b/) }

    assert status.success?, stderr
    assert removal, "expected the stale gateway to be removed, got #{calls}"
    assert run, "expected a new gateway, got #{calls}"
    assert_operator removal, :<, run
  end

  # Running agents keep their egress while the new image builds.
  def test_ensure_builds_the_replacement_image_before_removing_a_stale_gateway
    _, stderr, status = run_cli("ensure", "STUB_GATEWAY_FINGERPRINT" => "stale", "STUB_PODMAN_IMAGE_MISSING" => "true")
    build = calls.index { _1.start_with?("build ") }
    removal = calls.index { _1.match?(/rm --force\b.*#{GATEWAY}/) }

    assert status.success?, stderr
    assert build, "expected a build, got #{calls}"
    assert_operator build, :<, removal
  end

  def test_ensure_keeps_a_stale_gateway_when_its_replacement_fails_to_build
    _, _, status = run_cli("ensure", "STUB_GATEWAY_FINGERPRINT" => "stale", "STUB_PODMAN_IMAGE_MISSING" => "true",
                                     "STUB_PODMAN_BUILD_FAILURE" => "true")

    refute status.success?
    assert_empty(calls.grep(/rm --force\b.*#{GATEWAY}/))
  end

  def test_ensure_restarts_an_exited_gateway
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "exited")

    assert status.success?, stderr
    assert(calls.any? { _1.match?(/\A(?:container )?start\b.*#{GATEWAY}/) }, calls.inspect)
    assert_empty(calls.grep(/\A(?:container )?rm\b/))
  end

  def test_ensure_creates_an_absent_network
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_NETWORK" => "absent")

    assert status.success?, stderr
    assert_includes calls, "network create --disable-dns --opt metric=200 --label io.pipelines.sandbox.network=shared pipelines-sandbox-net"
  end

  def test_ensure_refuses_an_unmanaged_gateway_container
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "unmanaged")

    refute status.success?
    assert_includes stderr, GATEWAY
    assert_empty(calls.grep(/\A(?:container )?(?:rm|run)\b/))
  end

  def test_ensure_refuses_an_unlabelled_network
    unlabelled = { "name" => "pipelines-sandbox-net", "network_interface" => "podman7", "internal" => false, "dns_enabled" => false,
                   "subnets" => [ { "subnet" => "10.89.7.0/24", "gateway" => "10.89.7.1" } ], "containers" => {} }
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_NETWORK_JSON" => JSON.generate([ unlabelled ]))

    refute status.success?
    assert_includes stderr, "pipelines-sandbox-net"
    assert_empty(calls.grep(/\A(?:container )?(?:rm|run)\b/))
  end

  def test_ensure_refuses_rootless_podman_before_touching_anything_else
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_ROOTLESS" => "true")

    refute status.success?
    assert_match(/rootless/i, stderr)
    assert_empty(calls.grep(/\A(?:network|machine ssh|build|run|container rm|rm)\b/))
  end

  def test_ensure_refuses_a_remote_engine_that_is_not_the_local_machine
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_CONNECTION_URI" => "ssh://root@127.0.0.1:1/run/podman/podman.sock")

    refute status.success?
    refute_empty stderr
    refute File.exist?(@nft_log)
  end

  def test_ensure_names_the_gateway_logs_when_it_never_becomes_ready
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY_UNREADY" => "true")

    refute status.success?
    assert_includes stderr, "podman logs #{GATEWAY}"
  end

  def test_ensure_names_the_gateway_logs_when_it_stops_while_starting
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY_UNREADY" => "exited")

    refute status.success?
    assert_includes stderr, "podman logs #{GATEWAY}"
  end

  def test_ensure_fails_when_the_firewall_cannot_be_applied
    _, stderr, status = run_cli("ensure", "STUB_FIREWALL_FAILURE" => "true")

    refute status.success?
    refute_empty stderr
  end

  def test_ensure_refuses_a_missing_ca
    FileUtils.rm_rf(File.join(@state, "ca"))
    _, stderr, status = run_cli("ensure")

    refute status.success?
    assert_includes stderr, "openssl genpkey"
    assert_empty(calls.grep(/\A(?:run|build|container rm|rm)\b/))
  end

  def test_fingerprints_are_printed_and_differ
    agent, agent_stderr, agent_status = run_cli("fingerprint")
    gateway, gateway_stderr, gateway_status = run_cli("fingerprint", "--gateway")

    assert agent_status.success?, agent_stderr
    assert gateway_status.success?, gateway_stderr
    assert_match(/\A\h{64}\n\z/, agent)
    assert_match(/\A\h{64}\n\z/, gateway)
    refute_equal agent, gateway
  end

  def test_run_agent_refuses_the_gateways_own_name
    _, stderr, status = run_cli("run-agent", GATEWAY, "--interactive", "image")

    refute status.success?
    refute_empty stderr
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_refuses_a_name_outside_the_agent_pattern
    _, _, status = run_cli("run-agent", "other-name", "--interactive", "image")

    refute status.success?
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_refuses_a_copy_that_is_not_in_the_primary_checkout
    copy = File.join(@workspace, "copy", ".sandbox", "bin")
    FileUtils.mkdir_p(copy)
    %w[sandbox-network sandbox_network.rb].each { FileUtils.cp(File.join(SANDBOX_DIR, "bin", _1), copy) }

    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "image", helper: File.join(copy, "sandbox-network"))

    refute status.success?
    assert_match(/primary/i, stderr)
    assert_empty(calls.grep(/\Arun\b/))
  end

  # The primary check is structural: a clone's copy of the helper sits in
  # .sandbox/worktrees/<name> and has its own .git directory, which the old
  # `git rev-parse --git-common-dir` check took for a primary.
  def test_sandbox_network_refuses_to_run_from_a_clone
    clone = File.join(@workspace, "primary", ".sandbox", "worktrees", "gh-1")
    FileUtils.mkdir_p(File.join(clone, ".sandbox"))
    _, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => File::NULL }, "git", "init", "-q", clone)
    assert status.success?
    FileUtils.cp_r(File.join(SANDBOX_DIR, "bin"), File.join(clone, ".sandbox", "bin"))
    FileUtils.cp_r(GATEWAY_DIR, File.join(clone, ".sandbox", "gateway"))

    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "image", helper: File.join(clone, ".sandbox", "bin", "sandbox-network"))

    refute status.success?, "a clone's copy must not run"
    assert_match(/primary/i, stderr)
    assert_empty(calls.grep(/\Arun\b/))
  end

  # run-agent is the only owner of the agent's hardening: callers append
  # arguments after agent_args, so these would otherwise override it.
  def test_run_agent_refuses_hardening_flags_from_callers
    {
      "--cap-add" => "SYS_ADMIN", "--cap-drop" => "NONE", "--privileged" => nil, "--security-opt" => "seccomp=unconfined",
      "--pids-limit" => "0", "--network" => "host", "--net" => "host", "--userns" => "host", "--device" => "/dev/fuse"
    }.each do |flag, value|
      spellings = value ? [ [ flag, value ], [ "#{flag}=#{value}" ] ] : [ [ flag ], [ "#{flag}=true" ] ]
      spellings.each do |spelling|
        _, stderr, status = run_cli("run-agent", AGENT, *spelling, "image")

        refute status.success?, spelling.join(" ")
        assert_includes stderr, flag, spelling.join(" ")
      end
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  # What attach-worktree passes must keep working, and a longer flag that merely
  # starts like a hardening flag is not one.
  def test_run_agent_accepts_the_arguments_attach_passes
    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "--tty", "--memory", "3g", "--publish", "127.0.0.1:3001:3000",
                                "--mount", "type=volume,src=v,dst=/v", "--network-alias=box", "image")

    assert status.success?, stderr
    assert_includes calls.find { _1.start_with?("run ") }, "--network-alias=box"
  end

  # D7 (GH #268): run-agent CONTAINER [PODMAN_ARGS] -- IMAGE [CMD]. The command after the image is the agent's own;
  # only what comes before the first `--` is scanned, and the `--` is passed to podman.
  def test_run_agent_scans_nothing_after_the_boundary_and_passes_the_boundary_to_podman
    [
      [ "img", "ruby", "-e", "puts 2 * 3" ],
      [ "img", "bash", "-ce", "ls *" ],
      [ "img", "grep", "-e", "GH_TOKEN", "f" ],
      [ "img", "--name", "x", "--privileged" ]
    ].each do |after|
      File.delete(@log) if File.exist?(@log)
      _, stderr, status = run_cli("run-agent", AGENT, "--", *after)

      assert status.success?, "#{after.join(" ")}: #{stderr}"
      assert calls.find { _1.start_with?("run ") }&.end_with?(" -- #{after.join(" ")}"), "#{after.join(" ")}: #{calls}"
    end
  end

  def test_run_agent_keeps_the_caller_arguments_before_the_boundary_and_the_image_after_it
    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "--tty", "--memory", "3g", "--network-alias=box", "--", "example/image:tag", "bash")

    assert status.success?, stderr
    run = calls.find { _1.start_with?("run ") }
    assert_includes run, "--interactive --tty --memory 3g --network-alias=box -- example/image:tag bash"
    assert_operator run.index("--name #{AGENT}"), :<, run.index(" -- example/image:tag")
  end

  # With no boundary everything is scanned (fail closed): a command's -e is still an environment flag.
  def test_run_agent_without_a_boundary_still_scans_the_image_command
    _, stderr, status = run_cli("run-agent", AGENT, "img", "ruby", "-e", "puts 2 * 3")

    refute status.success?
    refute_empty stderr
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_refuses_flags_before_the_boundary_whatever_follows_it
    [
      [ "--env", "GH_TOKEN=x" ], [ "--privileged" ], [ "--cap-add", "SYS_ADMIN" ], [ "--env-file", "f" ], [ "--name", "other" ],
      [ "--secret", "s,type=env,target=X" ]
    ].each do |spelling|
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "--", "img")

      refute status.success?, spelling.join(" ")
      refute_empty stderr, spelling.join(" ")
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  # pflag takes the next argument as a flag's value even when that argument is `--`, so a flag that takes a value
  # right before the boundary would turn the boundary into its value and let `--privileged` parse as a flag.
  def test_run_agent_refuses_a_flag_that_would_swallow_the_boundary
    [
      [ "--label", "--", "--privileged", "img" ],
      [ "-e", "--", "img" ],
      [ "--env", "--", "img" ],
      [ "--memory", "--", "img" ],
      [ "--mount", "--", "--privileged", "img" ]
    ].each do |arguments|
      _, stderr, status = run_cli("run-agent", AGENT, *arguments)

      refute status.success?, arguments.join(" ")
      refute_empty stderr, arguments.join(" ")
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  # Architect #12: a boolean flag the guard does not know cannot be told from a flag with a value.
  def test_run_agent_refuses_an_unlisted_boolean_flag_before_the_boundary_and_hints_at_the_equals_form
    _, stderr, status = run_cli("run-agent", AGENT, "--read-only", "--", "img")

    refute status.success?
    assert_includes stderr, "--flag=value"
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_accepts_the_boolean_flags_attach_and_the_integration_script_use_before_the_boundary
    [ %w[-i], %w[-t], %w[-d], %w[-it], %w[-ti], %w[--interactive], %w[--tty], %w[--detach], %w[--rm], %w[--interactive --tty], [ "--read-only=true" ] ].each do |flags|
      File.delete(@log) if File.exist?(@log)
      _, stderr, status = run_cli("run-agent", AGENT, *flags, "--", "img")

      assert status.success?, "#{flags.join(" ")}: #{stderr}"
      assert calls.find { _1.start_with?("run ") }&.end_with?("#{flags.join(" ")} -- img"), flags.join(" ")
    end
  end

  def test_run_agent_accepts_the_boundary_as_the_first_podman_argument
    _, stderr, status = run_cli("run-agent", AGENT, "--", "img")

    assert status.success?, stderr
    assert calls.find { _1.start_with?("run ") }&.end_with?(" -- img")
  end

  # D8: a newline is refused, never stripped; the cluster regex needs /m and names must be whole.
  def test_run_agent_refuses_environment_spellings_that_hide_behind_a_newline
    [
      [ "-eGH_TOKEN=real\n" ], [ "-ieOP_SERVICE_ACCOUNT_TOKEN=x\n" ], [ "-e", "GH_TOKEN\n" ], [ "--env", "OP_X\n=1" ],
      [ "--secret", "s,type=env\n,target=GH_TOKEN" ], [ "--secret=s,type=env,target=X\n" ]
    ].each do |spelling|
      File.delete(@log) if File.exist?(@log)
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "--", "img")

      refute status.success?, spelling.inspect
      refute_empty stderr, spelling.inspect
      assert_empty(calls.grep(/\Arun\b/), spelling.inspect)
    end
  end

  def test_run_agent_refuses_an_environment_name_that_is_not_a_whole_identifier
    [ [ "--env", "A B=1" ], [ "-e", "BAD-NAME=1" ], [ "--env=9X=1" ], [ "-e", "FOO.BAR" ] ].each do |spelling|
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "--", "img")

      refute status.success?, spelling.inspect
      refute_empty stderr, spelling.inspect
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_accepts_a_newline_in_the_value_of_an_ordinary_variable
    _, stderr, status = run_cli("run-agent", AGENT, "--env", "FOO=a\nb", "--", "img")

    assert status.success?, stderr
    assert_includes File.read(@log), "--env FOO=a\nb -- img"
  end

  # Architect #3: agents never get the Rails keys, and a caller can neither pass nor inherit them.
  def test_run_agent_refuses_the_rails_secret_variables_in_every_spelling
    [
      [ "--env", "RAILS_MASTER_KEY" ], [ "-e", "SECRET_KEY_BASE=x" ], [ "--env=RAILS_MASTER_KEY=x" ], [ "-eRAILS_MASTER_KEY=x" ],
      [ "-ie", "SECRET_KEY_BASE" ], [ "-teSECRET_KEY_BASE" ], [ "-e=RAILS_MASTER_KEY" ]
    ].each do |spelling|
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "--", "img")

      refute status.success?, spelling.join(" ")
      assert_match(/RAILS_MASTER_KEY|SECRET_KEY_BASE/, stderr, spelling.join(" "))
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_unsets_the_rails_secret_variables_for_podman
    spy_log = File.join(@workspace, "spy.log")
    wrapper = podman_wrapper(<<~BASH)
      if [[ "$1" == run && " $* " != *" --detach "* ]]; then { echo "ARGS $*"; env; } >> "#{spy_log}"; fi
    BASH
    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "--", "image", "PATH" => "#{wrapper}:#{STUB_BIN}:#{ENV.fetch("PATH")}",
                                "RAILS_MASTER_KEY" => "test-rails-sentinel", "SECRET_KEY_BASE" => "test-secret-key-base-sentinel")
    seen = File.read(spy_log)

    assert status.success?, stderr
    assert_empty seen.lines.grep(/\A(?:RAILS_MASTER_KEY|SECRET_KEY_BASE)=/)
    refute_includes seen, "test-rails-sentinel"
    refute_includes seen, "test-secret-key-base-sentinel"
    refute_includes File.read(@env_log), "sentinel"
  end

  # The caller's flags come after agent_args and would otherwise override a
  # phantom or hand the agent 1Password access.
  def test_run_agent_refuses_environment_flags_that_set_a_phantom_or_reach_1password
    [
      [ [ "--env", "OPENAI_API_KEY" ], "OPENAI_API_KEY" ],
      [ [ "-e", "GH_TOKEN=x" ], "GH_TOKEN" ],
      [ [ "--env=MISTRAL_API_KEY=x" ], "MISTRAL_API_KEY" ],
      [ [ "--env", "OP_SERVICE_ACCOUNT_TOKEN" ], "OP_SERVICE_ACCOUNT_TOKEN" ],
      [ [ "--env-host" ], "--env-host" ],
      [ [ "--env-file=f" ], "--env-file" ],
      [ [ "--env-file", "f" ], "--env-file" ]
    ].each do |spelling, named|
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "image")

      refute status.success?, spelling.join(" ")
      assert_includes stderr, named, spelling.join(" ")
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  # Spellings the plain `--env NAME` check let through: attached values,
  # pflag shorthand clusters ending in e, bare OP_ names, --env-merge, an
  # env-type --secret, and globs that copy the caller's environment.
  def test_run_agent_refuses_the_remaining_environment_spellings
    accepted = []
    [
      [ [ "-eGH_TOKEN=x" ], "GH_TOKEN" ],
      [ [ "-ie", "GH_TOKEN=x" ], "GH_TOKEN" ],
      [ [ "-tie", "OP_SERVICE_ACCOUNT_TOKEN=ops_x" ], "OP_SERVICE_ACCOUNT_TOKEN" ],
      [ [ "-eOP_X" ], "OP_X" ],
      [ [ "--env-merge", "GH_TOKEN=x" ], "--env-merge" ],
      [ [ "--env-merge=X=1" ], "--env-merge" ],
      [ [ "--secret", "s,type=env,target=GH_TOKEN" ], "--secret" ],
      [ [ "--secret=s,type=env,target=X" ], "--secret" ],
      [ [ "--env", "*" ], "*" ],
      [ [ "--env", "OP*" ], "OP*" ],
      [ [ "--env=GH*" ], "GH*" ]
    ].each do |spelling, named|
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "image")

      accepted << spelling.join(" ") if status.success?
      assert_includes stderr, named, spelling.join(" ") unless status.success?
    end

    assert_empty accepted, "run-agent accepted these spellings"
  end

  # The refusal must not over-match.
  def test_run_agent_still_accepts_harmless_flags_and_container_commands
    [
      [ "-it", "image" ], [ "-d", "image" ], [ "--detach", "image" ], [ "--secret", "s", "image" ],
      [ "-e", "FOO=1", "image" ], [ "image", "bash", "-lec", "echo hi" ]
    ].each do |spelling|
      File.delete(@log) if File.exist?(@log)
      _, stderr, status = run_cli("run-agent", AGENT, *spelling)

      assert status.success?, "#{spelling.join(" ")}: #{stderr}"
      assert(calls.any? { _1.start_with?("run ") }, spelling.join(" "))
    end
  end

  def test_run_agent_refuses_the_remaining_spellings_of_an_owned_environment_variable
    [
      [ [ "-e", "GH_TOKEN" ], "GH_TOKEN" ],
      [ [ "--env=OP_SERVICE_ACCOUNT_TOKEN=ops_x" ], "OP_SERVICE_ACCOUNT_TOKEN" ],
      [ [ "-e=OP_CONNECT_TOKEN" ], "OP_CONNECT_TOKEN" ],
      [ [ "--env", "OP_X=1" ], "OP_X" ],
      [ [ "--env-host=true" ], "--env-host" ]
    ].each do |spelling, named|
      _, stderr, status = run_cli("run-agent", AGENT, *spelling, "image")

      refute status.success?, spelling.join(" ")
      assert_includes stderr, named, spelling.join(" ")
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_accepts_an_ordinary_environment_variable_with_a_value
    _, stderr, status = run_cli("run-agent", AGENT, "--env", "FOO=1", "-e", "BAR", "image")

    assert status.success?, stderr
    assert_includes calls.find { _1.start_with?("run ") }, "--env FOO=1"
  end

  # Guard: refusing the phantom names must not refuse other secrets passed by name.
  def test_run_agent_still_accepts_other_environment_variables
    _, stderr, status = run_cli("run-agent", AGENT, "--env", "YAHOO_API_KEY", "--env=OTHER=1", "image")

    assert status.success?, stderr
    assert_includes calls.find { _1.start_with?("run ") }, "--env YAHOO_API_KEY"
  end

  def test_run_agent_scrubs_op_variables_and_never_hands_a_leftover_gh_token_to_podman
    SandboxFixtures.write_secret(File.join(@state, "gh-token"), "github_pat_real\n")
    spy_log = File.join(@workspace, "spy.log")
    wrapper = podman_wrapper(<<~BASH)
      if [[ "$1" == run && " $* " != *" --detach "* ]]; then { echo "ARGS $*"; env; } >> "#{spy_log}"; fi
    BASH
    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "image", "PATH" => "#{wrapper}:#{STUB_BIN}:#{ENV.fetch("PATH")}",
                                                                              "OP_SERVICE_ACCOUNT_TOKEN" => "ops_caller", "OP_CONNECT_TOKEN" => "connect")
    seen = File.read(spy_log)

    assert status.success?, stderr
    assert_empty seen.lines.grep(/\AOP_/)
    refute_includes seen, "ops_caller"
    refute_includes seen, "github_pat_real"
    assert_includes seen, "GH_TOKEN=github_pat_sandbox_phantom"
    refute_includes File.read(@env_log), "github_pat_real"
  end

  def test_run_agent_runs_podman_with_the_agent_args_and_the_proxy_environment
    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "example/image:tag")
    run = calls.find { _1.start_with?("run ") }
    token = File.read(File.join(@state, "proxy-token")).strip
    proxy = "http://nono:#{token}@sandbox-gateway:3128"
    environment = File.read(@env_log).split("\0").to_h { _1.split("=", 2) }

    assert status.success?, stderr
    assert run, "expected podman run, got #{calls}"
    ["--network pipelines-sandbox-net", "--add-host sandbox-gateway:10.89.7.2", "--dns=127.0.0.1", "--cap-drop ALL",
     "--cap-add CHOWN,DAC_OVERRIDE,FOWNER,FSETID", "--pids-limit 2048", "--interactive", "--name #{AGENT}", "example/image:tag"].each { assert_includes run, _1 }
    refute_includes run, token
    refute_includes run, "ca-key.pem"
    %w[HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy].each { assert_equal proxy, environment[_1], _1 }
    assert_includes run, "--env NO_PROXY=localhost,127.0.0.1,::1,sandbox-gateway,sandbox-gateway.internal"
    EXPECTED_PHANTOM_VALUES.each { |name, value| assert_equal value, environment[name], name }
    assert_empty environment.keys.grep(/\AOP_/)
  end

  def test_ensure_connects_a_running_gateway_that_is_off_the_shared_network
    FileUtils.mkdir_p(File.join(@podman_state, "containers"))
    File.write(File.join(@podman_state, "containers", "#{GATEWAY}.json"), JSON.generate(
      "Name" => GATEWAY, "Id" => "abc", "State" => { "Status" => "running" }, "NetworkIPs" => {},
      "Config" => { "Labels" => { "io.pipelines.sandbox.egress" => "gateway", "io.pipelines.sandbox.gateway-config" => gateway_fingerprint } }
    ))
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    assert_includes calls, "network connect --ip 10.89.7.2 pipelines-sandbox-net #{GATEWAY}"
    assert_empty(calls.grep(/\A(?:container )?(?:rm|run|build)\b/))
  end

  def test_ensure_does_not_reconnect_a_gateway_already_on_the_network
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    assert_empty(calls.grep(/\Anetwork connect\b/))
  end

  def test_ensure_reports_a_failed_image_build_and_starts_nothing
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent", "STUB_PODMAN_IMAGE_MISSING" => "true", "STUB_PODMAN_BUILD_FAILURE" => "true")

    refute status.success?
    assert_includes stderr, "build of the gateway image failed"
    assert_empty(calls.grep(/\Arun\b/))
    refute File.exist?(@nft_log)
  end

  def test_ensure_skips_the_build_when_the_image_exists
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent")

    assert status.success?, stderr
    assert_empty(calls.grep(/\Abuild\b/))
    assert(calls.any? { _1.start_with?("run --detach") }, calls.inspect)
  end

  def test_ensure_refuses_a_state_directory_others_can_read
    File.chmod(0o755, @state)
    _, stderr, status = run_cli("ensure")

    refute status.success?
    assert_includes stderr, "chmod 700"
    assert_empty(calls.grep(/\A(?:network|machine ssh|build|run|rm)\b/))
  end

  def test_ensure_refuses_an_unsafe_existing_network_before_the_gateway
    network = { "name" => "pipelines-sandbox-net", "network_interface" => "podman7", "internal" => true, "dns_enabled" => false,
                "subnets" => [ { "subnet" => "10.89.7.0/24", "gateway" => "10.89.7.1" } ],
                "labels" => { "io.pipelines.sandbox.network" => "shared" }, "options" => { "metric" => "200" }, "containers" => {} }
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_NETWORK_JSON" => JSON.generate([ network ]))

    refute status.success?
    assert_includes stderr, "internal"
    assert_empty(calls.grep(/\A(?:container )?(?:rm|run|start)\b|machine ssh/))
  end

  def test_ensure_prints_usage_for_unknown_or_malformed_commands
    [ [], [ "bogus" ], [ "ensure", "extra" ], [ "fingerprint", "--bogus" ], [ "fingerprint", "--gateway", "extra" ], [ "run-agent" ],
      [ "load-credentials", "extra" ] ].each do |arguments|
      _, stderr, status = run_cli(*arguments)

      refute status.success?, arguments.inspect
      assert_includes stderr, "Usage:", arguments.inspect
      assert_includes stderr, "load-credentials", arguments.inspect
      assert_includes stderr, "run-agent CONTAINER [PODMAN_RUN_ARGS...] -- IMAGE", arguments.inspect
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_fingerprint_without_a_ca_explains_how_to_create_one
    FileUtils.rm_rf(File.join(@state, "ca"))
    _, stderr, status = run_cli("fingerprint")

    refute status.success?
    assert_includes stderr, "openssl genpkey"
  end

  def test_agent_fingerprint_needs_the_network_to_exist
    _, stderr, status = run_cli("fingerprint", "STUB_PODMAN_NETWORK" => "absent")

    refute status.success?
    assert_includes stderr, "sandbox-network ensure"
  end

  def test_gateway_fingerprint_does_not_need_podman
    agent, = run_cli("fingerprint", "STUB_PODMAN_NETWORK" => "absent")
    gateway, stderr, status = run_cli("fingerprint", "--gateway", "STUB_PODMAN_NETWORK" => "absent")

    assert_empty agent
    assert status.success?, stderr
    assert_match(/\A\h{64}\n\z/, gateway)
  end

  def test_run_agent_passes_the_secrets_only_through_the_environment
    _, stderr, status = run_cli("run-agent", AGENT, "image")
    environment = File.read(@env_log)

    assert status.success?, stderr
    run = calls.find { _1.start_with?("run ") }
    EXPECTED_PHANTOM_VALUES.each do |name, value|
      assert_includes environment, "#{name}=#{value}\0"
      assert_includes run, "--env #{name}"
      refute_includes run, value
    end
    refute_match(/^OP_/, environment.split("\0").join("\n"))
    assert_includes run, "--env HTTP_PROXY"
  end

  def test_run_agent_names_the_container_it_validated
    _, stderr, status = run_cli("run-agent", AGENT, "image")

    assert status.success?, stderr
    assert_match(/\Arun --name #{AGENT} /, calls.find { _1.start_with?("run ") })
  end

  def test_run_agent_refuses_a_caller_supplied_name
    %W[--name --name=other].each do |flag|
      arguments = flag == "--name" ? [flag, "other"] : [flag]
      _, stderr, status = run_cli("run-agent", AGENT, *arguments, "image")

      refute status.success?, flag
      assert_includes stderr, "--name"
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_reconciles_the_gateway_and_firewall_before_launching
    _, stderr, status = run_cli("run-agent", AGENT, "image")

    assert status.success?, stderr
    assert_operator calls.index { _1.start_with?("machine ssh") }, :<, calls.index { _1.start_with?("run ") }
  end

  def test_run_agent_does_not_launch_when_the_gateway_is_not_ready
    _, stderr, status = run_cli("run-agent", AGENT, "image", "STUB_PODMAN_GATEWAY_UNREADY" => "exited")

    refute status.success?
    assert_includes stderr, "podman logs #{GATEWAY}"
    assert_empty(calls.grep(/\Arun\b/))
  end

  def test_run_agent_refuses_reserved_sandbox_names
    %w[pipelines-sandbox pipelines-sandbox-gateway pipelines-sandbox-x].each do |name|
      _, _, status = run_cli("run-agent", name, "image")

      refute status.success?, name
    end
    assert_empty(calls.grep(/\Arun\b/))
  end

  # Coverage pass (GH #268): branches the first red pass left unasserted.

  # `podman build` is spawned, not captured, so it has its own environment argument.
  def test_the_gateway_image_build_gets_no_op_variables_either
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent", "STUB_PODMAN_IMAGE_MISSING" => "true", "OP_SESSION_stub" => "session-sentinel", "OP_SERVICE_ACCOUNT_TOKEN" => "ops_test_sentinel")

    assert status.success?, stderr
    assert calls.any? { _1.start_with?("build ") }, "expected a build, got #{calls}"
    assert_equal [], File.readlines(@podman_op_env_log, chomp: true), "podman saw OP_* variables"
  end

  # The read is the first thing load-credentials does: not even the state directory is looked at before it.
  def test_a_failed_op_read_comes_before_the_state_directory_check
    File.chmod(0o755, @state)
    _, stderr, status = run_cli("load-credentials", "STUB_OP_FAILURE" => "true")

    assert_equal 1, status.exitstatus
    assert_includes stderr, 'eval "$(op signin)"'
    refute_includes stderr, "must have mode 700"
    assert_empty calls
  end

  # Two pushes must not interleave: the exec -i and the checks run while the lock is held.
  def test_load_credentials_holds_the_lock_while_it_pushes_and_checks
    probe = File.join(@workspace, "lock-probe")
    lock = File.join(@state, "lock")
    wrapper = podman_wrapper(<<~BASH)
      case "$1 $2" in
        "exec -i"|"exec #{GATEWAY}")
          ruby -e 'File.open(ARGV[0]) { |f| puts(f.flock(File::LOCK_EX | File::LOCK_NB) ? "free" : "held") }' "#{lock}" >> "#{probe}"
          ;;
      esac
    BASH
    _, stderr, status = run_cli("load-credentials", "PATH" => "#{wrapper}:#{STUB_BIN}:#{ENV.fetch("PATH")}")

    assert status.success?, stderr
    probes = File.readlines(probe, chomp: true)
    assert_operator probes.size, :>=, 4, "expected the push and three checks to be probed: #{probes}"
    assert_equal [ "held" ], probes.uniq
  end

  # "No value leaks" means no file anywhere: not the podman, op, nft or env logs, not the state directory, not the stub's
  # credential store. The one legitimate copy is the base64 of the three gateway values on the store's stdin.
  def test_no_value_reaches_any_file_in_any_outcome
    failing_check = podman_wrapper(<<~BASH)
      case "$*" in
        *"gateway-cred-read --check"*) exit 1 ;;
      esac
    BASH
    outcomes = [
      {},
      { "STUB_PODMAN_STORE_FAILURE" => "true" },
      { "STUB_OP_RAW_OUTPUT" => JSON.generate(raw_list(ENVIRONMENT_SECRETS.except("MISTRAL_API_KEY"))) },
      { "STUB_OP_RAW_OUTPUT" => JSON.generate(raw_list(ENVIRONMENT_SECRETS) + raw_list("GH_TOKEN" => "github_pat_test_second")) },
      { "STUB_OP_RAW_OUTPUT" => JSON.generate(raw_list(ENVIRONMENT_SECRETS)).sub("}]", "}") },
      { "PATH" => "#{failing_check}:#{STUB_BIN}:#{ENV.fetch("PATH")}" },
      { "SANDBOX_OP_ENVIRONMENT" => "" }
    ]
    outcomes.each_with_index do |extra, index|
      FileUtils.rm_rf(@podman_state)
      [ @log, @stdin_log, @op_log, @env_log, @nft_log ].each { FileUtils.rm_f(_1) }
      stdout, stderr, = run_cli("load-credentials", **extra)

      ENVIRONMENT_SECRETS.each do |name, value|
        encoded = Base64.strict_encode64(value)
        [ [ "stdout", stdout ], [ "stderr", stderr ] ].each do |where, text|
          refute_includes text, value, "outcome #{index}: #{name} in #{where}"
          refute_includes text, encoded, "outcome #{index}: #{name} (base64) in #{where}"
        end
        Dir.glob(File.join(@workspace, "**", "*"), File::FNM_DOTMATCH).select { File.file?(_1) }.each do |file|
          content = File.binread(file)
          label = "outcome #{index}: #{name} in #{file.delete_prefix(@workspace)}"
          refute_includes content, value, label
          next if file == @stdin_log && GATEWAY_VALUES.key?(name)

          refute_includes content, encoded, "#{label} (base64)"
        end
      end
    end
  end

  # A warning names the capture entry and the credential, so the fix is obvious.
  def test_a_failed_check_names_the_capture_entry_and_the_credential
    wrapper = podman_wrapper(<<~BASH)
      case "$*" in
        *"gateway-cred-read --check"*"MISTRAL_API_KEY") exit 1 ;;
      esac
    BASH
    _, stderr, status = run_cli("load-credentials", "PATH" => "#{wrapper}:#{STUB_BIN}:#{ENV.fetch("PATH")}")

    assert status.success?, stderr
    assert_includes stderr, "credential mistral (MISTRAL_API_KEY) is unavailable"
    refute_includes stderr, "github_api"
  end

  # The boundary guard fires only for a flag: the value of a flag that takes one is fine right before `--`.
  def test_run_agent_accepts_a_plain_flag_value_right_before_the_boundary
    [ %w[--workdir /app], %w[--user root], %w[--entrypoint bash], %w[--hostname box], %w[-w /app] ].each do |flag_and_value|
      File.delete(@log) if File.exist?(@log)
      _, stderr, status = run_cli("run-agent", AGENT, *flag_and_value, "--", "img", "cmd")

      assert status.success?, "#{flag_and_value.join(" ")}: #{stderr}"
      assert calls.find { _1.start_with?("run ") }&.end_with?("#{flag_and_value.join(" ")} -- img cmd"), flag_and_value.join(" ")
    end
  end

  # D8: a lone carriage return is as much of a separator trick as a line feed.
  def test_run_agent_refuses_a_carriage_return_or_line_feed_in_a_secret_value_and_says_why
    [ "s\r", "s,type=mount\r,target=X", "s\n", "s,target=X\r\n" ].each do |value|
      [ [ "--secret", value ], [ "--secret=#{value}" ] ].each do |spelling|
        File.delete(@log) if File.exist?(@log)
        _, stderr, status = run_cli("run-agent", AGENT, *spelling, "--", "img")

        refute status.success?, spelling.inspect
        assert_includes stderr, "newline", spelling.inspect
        assert_empty(calls.grep(/\Arun\b/), spelling.inspect)
      end
    end
  end

  private

  def calls
    File.exist?(@log) ? File.readlines(@log, chomp: true) : []
  end

  # The `exec` calls that check one credential through gateway-cred-read in the gateway (no timeout wrapper).
  def credential_checks = calls.grep(/\Aexec #{GATEWAY} gateway-cred-read --check /).sort

  def expected_checks
    snapshot = File.join(@state, "policy.json")
    capture = JSON.parse(File.read(snapshot))["credential_capture"] or flunk "the policy has no credential_capture"
    capture.values.map { "exec #{GATEWAY} gateway-cred-read --check #{_1.fetch("command").drop(1).join(" ")}" }.sort
  end

  # The stdin of the `exec -i` calls, as the podman stub logged it.
  def stdin_lines
    File.exist?(@stdin_log) ? File.readlines(@stdin_log, chomp: true) : []
  end

  # NAME => decoded value for each "NAME BASE64" line the gateway received.
  def pushed_values
    stdin_lines.reject { _1.start_with?("END ") }.to_h { |line| line.split(" ", 2).then { |name, encoded| [ name, Base64.strict_decode64(encoded) ] } }
  end

  def op_calls
    flunk "op was never called" unless File.exist?(@op_log)
    File.readlines(@op_log, chomp: true).map { JSON.parse(_1) }
  end

  def environments(secrets, name: "pipelines")
    JSON.generate(name => secrets)
  end

  # What `op environment secret list --format=json` prints: one entry per secret, duplicates possible.
  def raw_list(secrets)
    secrets.map { |name, value| { "name" => name, "value" => value, "concealed" => true } }
  end

  # Nothing the read-first design promises not to touch: no podman call, no lock, no state files, no firewall.
  def assert_untouched_state
    %w[lock policy.json].each { refute_path_exists File.join(@state, _1), "#{_1} was created" }
    refute_path_exists @nft_log
    refute_path_exists @stdin_log
  end

  # A PATH with podman and ruby but no `op`.
  def path_without_op
    directory = File.join(@workspace, "no-op-bin")
    FileUtils.mkdir_p(directory)
    File.symlink(File.join(STUB_BIN, "podman"), File.join(directory, "podman"))
    File.symlink(RbConfig.ruby, File.join(directory, "ruby"))
    "#{directory}:/usr/bin:/bin"
  end

  # Runs the block with the environment variables set (a nil value unsets one), then restores them.
  def with_environment(variables)
    saved = variables.keys.to_h { [ _1, ENV[_1] ] }
    variables.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
    result = nil
    capture_io { result = yield }
    result
  ensure
    saved.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end

  # A `podman` that runs the stub first, then the given bash; its exit status
  # is the stub's unless the body exits itself. Returns the directory for PATH.
  def podman_wrapper(body)
    directory = File.join(@workspace, "wrapper")
    FileUtils.mkdir_p(directory)
    path = File.join(directory, "podman")
    File.write(path, "#!/bin/bash\n\"#{File.join(STUB_BIN, "podman")}\" \"$@\"\nstatus=$?\n#{body}\nexit $status\n")
    File.chmod(0o755, path)
    directory
  end

  def cli_environment(extra = {})
    {
      "HOME" => @home,
      "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}",
      "STUB_PODMAN_STATE_DIR" => @podman_state,
      "STUB_PODMAN_LOG" => @log,
      "STUB_PODMAN_NFT_LOG" => @nft_log,
      "STUB_PODMAN_ENV_LOG" => @env_log,
      "STUB_PODMAN_STDIN_LOG" => @stdin_log,
      "STUB_PODMAN_OP_ENV_LOG" => @podman_op_env_log,
      "STUB_OP_LOG" => @op_log,
      "STUB_OP_ENVIRONMENTS" => environments(ENVIRONMENT_SECRETS),
      "SANDBOX_OP_ENVIRONMENT" => nil,
      "STUB_GATEWAY_FINGERPRINT" => gateway_fingerprint
    }.merge(ENV.keys.grep(/\AOP_/).to_h { [ _1, nil ] }).merge(extra)
  end

  def gateway_fingerprint
    @gateway_fingerprint ||= Open3.capture3(
      { "HOME" => @home, "PATH" => "#{STUB_BIN}:#{ENV.fetch("PATH")}", "STUB_PODMAN_STATE_DIR" => @podman_state },
      HELPER, "fingerprint", "--gateway"
    ).first.strip
  end

  # run_cli("ensure", "STUB_X" => "y") -- string keys add environment variables;
  # helper: points at another copy of the wrapper.
  def run_cli(*arguments, **extra)
    helper = extra.delete(:helper) || HELPER
    Open3.capture3(cli_environment(extra), helper, *arguments)
  end
end

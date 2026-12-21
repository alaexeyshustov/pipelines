require "minitest/autorun"
require "digest"
require "fileutils"
require "json"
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
#   read_op_token!(path)                           returns the 1Password service-account token (ops_..., mode 600)
#   PHANTOMS                                       {env name => fixed phantom value} the agent holds in place of secrets
#   agent_args(gateway_ip:, ca_cert:)              Array of `podman run` arguments
#   agent_fingerprint(gateway_ip:, ca_cert:, proxy_token:)  sha256 hex
#   gateway_fingerprint(sandbox_dir:, ca_cert:, proxy_token:, op_token:)
#                                                  sha256 hex over helper + gateway/ + CA cert + both tokens
#   gateway_run_args(address, fingerprint, state)  `podman run` arguments of the gateway (mounts op-token)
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

  # The gateway runs `op read` for the cmd:// captures (GH #268).
  def test_containerfile_installs_a_checksummed_op_and_the_capture_wrapper
    containerfile = read_gateway("Containerfile")

    assert_match(/^ARG OP_VERSION=\d+\.\d+\.\d+$/, containerfile)
    assert_match(/^ARG OP_SHA256_ARM64=\h{64}$/, containerfile)
    assert_match(/^ARG OP_SHA256_AMD64=\h{64}$/, containerfile)
    assert_match(/\bunzip\b/, containerfile)
    assert_includes containerfile, "op --version"
    assert_match(%r{^COPY\s+--chmod=0?755\s+op-read\.sh\s+/usr/local/bin/gateway-op-read$}, containerfile)
  end

  # The service-account token reaches only the capture wrapper, never nono's environment.
  def test_entrypoint_does_not_export_the_service_account_token
    refute_includes read_gateway("entrypoint.sh"), "OP_SERVICE_ACCOUNT_TOKEN"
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
  WRAPPER = "/usr/local/bin/gateway-op-read".freeze
  VAULT = "op://pipelines-sandbox-agent".freeze
  REFERENCES = {
    "github_api" => "#{VAULT}/github/token", "github_git" => "#{VAULT}/github/token",
    "openai" => "#{VAULT}/openai/credential", "mistral" => "#{VAULT}/mistral/credential"
  }.freeze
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
    refute_includes json, "phantom_format"
    # "--prefix github_pat_" is an argument; a value is the prefix followed by token characters.
    values = json_strings(JSON.parse(json)).grep(/(?:github_pat_|\bsk-|\bops_)[A-Za-z0-9_-]/)

    assert_empty values, "the policy holds what looks like a credential value"
  end

  def test_captures_run_the_wrapper_on_the_vault_reference_with_ttl_900_and_timeout_15
    capture.each do |name, entry|
      command = entry.fetch("command")

      assert_equal WRAPPER, command.first, name
      assert_equal REFERENCES.fetch(name), command.last, name
      assert_equal 900, entry.fetch("cache_ttl_secs"), name
      assert_equal 15, entry.fetch("timeout_secs"), name
    end
  end

  # The wrapper moves read_pat!'s github_pat_ check to request time; git needs user:token.
  def test_github_captures_demand_a_fine_grained_pat_and_git_adds_the_user
    %w[github_api github_git].each do |name|
      assert_includes capture.dig(name, "command").each_cons(2).to_a, %w[--prefix github_pat_], name
    end
    assert_includes capture.dig("github_git", "command").each_cons(2).to_a, %w[--basic x-access-token]
    refute_includes capture.dig("github_api", "command"), "--basic"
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

  # 1Password service-account token

  def test_read_op_token_accepts_a_service_account_token
    assert_equal "ops_test", SandboxNetwork.read_op_token!(write_token("ops_test\n"))
  end

  def test_read_op_token_refuses_anything_that_is_not_a_service_account_token
    %w[github_pat_abc ghp_abc eyJhbGciOi].each do |token|
      error = assert_raises(SandboxNetwork::Error, token) { SandboxNetwork.read_op_token!(write_token("#{token}\n")) }
      assert_includes error.message, "ops_"
    end
  end

  def test_read_op_token_refuses_a_token_that_others_can_read
    path = write_token("ops_test\n")
    File.chmod(0o644, path)

    assert_raises(SandboxNetwork::Error) { SandboxNetwork.read_op_token!(path) }
  end

  def test_read_op_token_explains_how_to_create_a_missing_token
    error = assert_raises(SandboxNetwork::Error) { SandboxNetwork.read_op_token!(File.join(@workspace, "op-token")) }

    assert_includes error.message, "op-token"
    assert_includes error.message, "sandbox-network.md"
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
    refute_includes joined, "op-token"
    refute_match(/(?<![A-Z0-9])OP_/, joined)
  end

  def test_gateway_run_args_mount_the_op_token_read_only
    arguments = SandboxNetwork.gateway_run_args("10.89.7.2", "fingerprint", "/state")

    assert_includes arguments, "type=bind,src=/state/op-token,dst=/run/gateway/op-token,ro"
    refute_includes arguments.join(" "), "ops_"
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

  def test_gateway_fingerprint_follows_the_helper_the_gateway_files_the_policy_the_ca_the_proxy_token_and_the_op_token
    sandbox_dir = File.join(@workspace, "sandbox")
    cert = File.join(write_ca, "ca-cert.pem")
    {
      "bin/sandbox-network" => "#!/bin/bash\n", "bin/sandbox_network.rb" => "# helper\n",
      "gateway/Containerfile" => "FROM scratch\n", "gateway/entrypoint.sh" => "#!/bin/bash\n",
      "gateway/policy.json" => "{}\n", "gateway/op-read.sh" => "#!/bin/bash\n"
    }.each do |relative, contents|
      FileUtils.mkdir_p(File.dirname(File.join(sandbox_dir, relative)))
      File.write(File.join(sandbox_dir, relative), contents)
    end
    fingerprint = ->(proxy_token: "t1", op_token: "o1") do
      SandboxNetwork.gateway_fingerprint(sandbox_dir: sandbox_dir, ca_cert: cert, proxy_token: proxy_token, op_token: op_token)
    end
    baseline = fingerprint.call
    assert_match(/\A\h{64}\z/, baseline)

    %w[bin/sandbox_network.rb bin/sandbox-network gateway/Containerfile gateway/entrypoint.sh gateway/policy.json gateway/op-read.sh].each do |relative|
      path = File.join(sandbox_dir, relative)
      original = File.read(path)
      File.write(path, "#{original}# changed\n")
      refute_equal baseline, fingerprint.call, relative
      File.write(path, original)
    end

    assert_equal baseline, fingerprint.call
    refute_equal baseline, fingerprint.call(proxy_token: "t2")
    refute_equal baseline, fingerprint.call(op_token: "o2")
    File.write(cert, SandboxFixtures.generate_ca.last.to_pem)
    refute_equal baseline, fingerprint.call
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

  def write_token(contents)
    path = File.join(@workspace, "op-token")
    SandboxFixtures.write_secret(path, contents)
    path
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

  def setup
    super
    @workspace = Dir.mktmpdir("sandbox-network-cli")
    @home = File.join(@workspace, "home")
    @state = SandboxFixtures.install(@home)
    @podman_state = File.join(@workspace, "podman-state")
    @log = File.join(@workspace, "podman.log")
    @nft_log = File.join(@workspace, "nft.log")
    @env_log = File.join(@workspace, "podman-env.log")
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
    assert_match(%r{src=\S+/op-token,dst=/run/gateway/op-token,ro}, run)
    refute_includes run, File.read(File.join(@state, "proxy-token")).strip
    refute_includes run, SandboxFixtures::OP_TOKEN
  end

  # After the gateway is created or started, each credential is checked once
  # through the wrapper inside it; the arguments come from the policy snapshot.
  def test_ensure_checks_every_credential_after_creating_the_gateway
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent")

    assert status.success?, stderr
    assert_equal expected_checks, credential_checks
    assert_operator calls.index { _1.start_with?("run --detach") }, :<, calls.index(credential_checks.first)
    refute_match(/warn/i, stderr)
  end

  # A hung `op` must not block ensure and every attach; nono's timeout_secs
  # bounds only what nono runs itself, so the exec is bounded with coreutils
  # timeout inside the gateway (macOS has none on the host).
  def test_ensure_bounds_each_credential_check_with_a_timeout_inside_the_gateway
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent")
    wrapper_calls = calls.grep(/gateway-op-read/)

    assert status.success?, stderr
    refute_empty wrapper_calls
    wrapper_calls.each { assert_match(/\Aexec #{GATEWAY} timeout 15 gateway-op-read --check /, _1) }
  end

  # The firewall must be in place before anything else runs in the gateway.
  def test_ensure_applies_the_firewall_before_checking_credentials_on_a_fresh_create
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent")
    firewall = calls.index { _1.match?(/\Amachine ssh\b.*\bnft -f -\z/) }
    first_check = calls.index { _1.include?("gateway-op-read --check") }

    assert status.success?, stderr
    assert firewall, "expected the firewall to be applied, got #{calls}"
    assert first_check, "expected a credential check, got #{calls}"
    assert_operator firewall, :<, first_check
  end

  def test_ensure_checks_every_credential_after_starting_an_exited_gateway
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "exited")

    assert status.success?, stderr
    assert_equal expected_checks, credential_checks
    assert_operator calls.index { _1.match?(/\A(?:container )?start\b.*#{GATEWAY}/) }, :<, calls.index(credential_checks.first)
  end

  def test_ensure_checks_every_credential_after_replacing_a_stale_gateway
    _, stderr, status = run_cli("ensure", "STUB_GATEWAY_FINGERPRINT" => "stale")

    assert status.success?, stderr
    assert_equal expected_checks, credential_checks
  end

  def test_ensure_does_not_check_credentials_on_a_running_unchanged_gateway
    _, stderr, status = run_cli("ensure")

    assert status.success?, stderr
    assert_empty credential_checks
  end

  def test_ensure_only_warns_when_a_credential_check_fails
    wrapper = podman_wrapper(<<~BASH)
      case "$*" in
        "exec #{GATEWAY} timeout 15 gateway-op-read --check"*"op://pipelines-sandbox-agent/openai/credential") exit 1 ;;
      esac
    BASH
    _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent", "PATH" => "#{wrapper}:#{STUB_BIN}:#{ENV.fetch("PATH")}")

    assert status.success?, stderr
    assert_match(/warn/i, stderr)
    assert_includes stderr, "openai"
    refute_includes stderr, "mistral"
    assert_equal expected_checks, credential_checks, "every credential is still checked"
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

  def test_run_agent_refuses_an_op_token_that_is_not_a_service_account_token
    File.write(File.join(@state, "op-token"), "github_pat_classic\n")
    _, stderr, status = run_cli("run-agent", AGENT, "--interactive", "image")

    refute status.success?
    assert_includes stderr, "ops_"
    assert_empty(calls.grep(/\Arun\b/))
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
    _, stderr, status = run_cli("run-agent", AGENT, "--env", "YAHOO_APP_PASSWORD", "--env=OTHER=1", "image")

    assert status.success?, stderr
    assert_includes calls.find { _1.start_with?("run ") }, "--env YAHOO_APP_PASSWORD"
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

  def test_ensure_refuses_a_bad_op_token_before_creating_anything
    {
      "not a service-account token" => -> { File.write(File.join(@state, "op-token"), "github_pat_classic\n") },
      "readable by others" => -> { File.chmod(0o644, File.join(@state, "op-token")) },
      "missing" => -> { FileUtils.rm_f(File.join(@state, "op-token")) }
    }.each do |description, breakage|
      SandboxFixtures.install(@home)
      breakage.call
      File.delete(@log) if File.exist?(@log)
      _, stderr, status = run_cli("ensure", "STUB_PODMAN_GATEWAY" => "absent", "STUB_PODMAN_NETWORK" => "absent")

      refute status.success?, description
      assert_includes stderr, "op-token", description
      assert_empty(calls.grep(/\A(?:network create|build|run|machine ssh)\b/), description)
    end
  end

  def test_gateway_fingerprint_follows_the_op_token_and_the_agent_fingerprint_does_not
    agent, = run_cli("fingerprint")
    gateway, = run_cli("fingerprint", "--gateway")
    SandboxFixtures.write_secret(File.join(@state, "op-token"), "ops_rotated\n")
    @gateway_fingerprint = nil
    agent_after, = run_cli("fingerprint")
    gateway_after, stderr, status = run_cli("fingerprint", "--gateway")

    assert status.success?, stderr
    assert_equal agent, agent_after
    refute_equal gateway, gateway_after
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
    [ [], [ "bogus" ], [ "ensure", "extra" ], [ "fingerprint", "--bogus" ], [ "fingerprint", "--gateway", "extra" ], [ "run-agent" ] ].each do |arguments|
      _, stderr, status = run_cli(*arguments)

      refute status.success?, arguments.inspect
      assert_includes stderr, "Usage:", arguments.inspect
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

  def test_gateway_fingerprint_without_an_op_token_is_a_clean_error_not_a_stack_trace
    FileUtils.rm_f(File.join(@state, "op-token"))
    stdout, stderr, status = run_cli("fingerprint", "--gateway")

    refute status.success?
    assert_empty stdout
    assert_includes stderr, "op-token"
    refute_match(/\.rb:\d+:in /, stderr)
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
    refute_includes run, SandboxFixtures::OP_TOKEN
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

  private

  def calls
    File.exist?(@log) ? File.readlines(@log, chomp: true) : []
  end

  # The `exec` calls that check one credential through the wrapper in the gateway.
  def credential_checks = calls.grep(/\Aexec #{GATEWAY} timeout 15 gateway-op-read --check /).sort

  def expected_checks
    snapshot = File.join(@state, "policy.json")
    capture = JSON.parse(File.read(snapshot))["credential_capture"] or flunk "the policy has no credential_capture"
    capture.values.map { "exec #{GATEWAY} timeout 15 gateway-op-read --check #{_1.fetch("command").drop(1).join(" ")}" }.sort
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
      "STUB_GATEWAY_FINGERPRINT" => gateway_fingerprint
    }.merge(extra)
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

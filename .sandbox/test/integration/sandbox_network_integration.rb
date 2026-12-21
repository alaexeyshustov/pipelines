#!/usr/bin/env ruby
# frozen_string_literal: true

# Manual end-to-end check of the egress gateway (GH #267) on the rootful Podman
# machine. Not part of the *_test.rb suite: it needs the real CA and the 1Password
# service-account op-token in ~/.config/pipelines-sandbox, builds/reconciles the
# real gateway, and runs one disposable agent.
#
#   ruby .sandbox/test/integration/sandbox_network_integration.rb <agent-image-tag>
#
# Run it from the primary checkout. Prints PASS/FAIL per check; exits 1 on any FAIL.

require "json"
require "net/http"
require "open3"
require "tempfile"

require_relative "../../bin/sandbox_network"

ROOT = File.expand_path("../../..", __dir__)
HELPER = File.join(ROOT, ".sandbox", "bin", "sandbox-network")
GATEWAY = "pipelines-sandbox-gateway"
LABEL = "io.pipelines.sandbox.egress=gateway"
AGENT = "pipelines-nettest-#{Process.pid}"
TABLE = "inet pipelines_sandbox"

IMAGE = ARGV.fetch(0) { abort "Usage: ruby #{$PROGRAM_NAME} <agent-image-tag>" }

# Serves on 3000 once the CA is installed; node ships in the profile images.
AGENT_SCRIPT = <<~'BASH'
  source /usr/local/lib/session-common.sh
  configure_sandbox_ca
  exec node -e 'require("http").createServer((_, r) => r.end("sandbox-ok")).listen(3000, "0.0.0.0")'
BASH

$failures = 0

# The fixed values the agent holds in place of the real credentials.
PHANTOMS = SandboxNetwork::PHANTOMS
POLICY_SNAPSHOT = File.join(Dir.home, ".config", "pipelines-sandbox", "policy.json")

# {credential name => wrapper arguments} from the policy snapshot the gateway runs.
def credential_references
  JSON.parse(File.read(POLICY_SNAPSHOT)).fetch("credential_capture").transform_values { _1.fetch("command").drop(1) }
end

# The real value, read inside the gateway; it never touches argv on the host.
def gateway_value(arguments) = podman("exec", GATEWAY, "gateway-op-read", *arguments).first

# true when the shell pipeline succeeds (grep found a match).
def shell(command) = run("sh", "-c", command).last

def run(*command)
  stdout, stderr, status = Open3.capture3(*command)
  [stdout, stderr, status.success?]
end

def check(name)
  passed, detail = yield
  puts "#{passed ? "PASS" : "FAIL"}  #{name}#{detail ? " (#{detail})" : ""}"
  $failures += 1 unless passed
rescue StandardError => error
  puts "FAIL  #{name} (#{error.class}: #{error.message})"
  $failures += 1
end

def podman(*args) = run("podman", *args)

# Runs inside the agent; returns [stdout, success].
def agent(*command, name: AGENT)
  stdout, _, ok = podman("exec", name, *command)
  [stdout.strip, ok]
end

def http_code(*curl_args)
  out, = agent("curl", "-sS", "--max-time", "20", "-o", "/dev/null", "-w", "%{http_code}", *curl_args)
  out
end

def tcp_blocked?(host, port)
  script = "require 'socket'; begin; Socket.tcp(ARGV[0], ARGV[1].to_i, connect_timeout: 4).close; exit 1; rescue StandardError; exit 0; end"
  _, blocked = agent("ruby", "-e", script, host, port.to_s)
  blocked
end

def gateway_id = podman("container", "inspect", "--format", "{{.Id}}", GATEWAY).first.strip

def machine_name = JSON.parse(podman("machine", "inspect").first).first.fetch("Name")

def start_agent
  _, stderr, ok = run(HELPER, "run-agent", AGENT, "--detach", "--platform", "linux/amd64",
                      "--publish", "127.0.0.1::3000", "--entrypoint", "bash", IMAGE, "-c", AGENT_SCRIPT)
  abort "run-agent failed: #{stderr}" unless ok
  wait_for_server
end

def wait_for_server
  60.times do
    _, ok = agent("curl", "-sS", "--max-time", "2", "http://127.0.0.1:3000")
    return if ok
    sleep 0.5
  end
  # The agent is removed on exit, so show its logs now.
  logs, = podman("logs", AGENT)
  abort "The agent's server on :3000 did not come up. Agent logs:\n#{logs}"
end

running, = podman("ps", "--filter", "label=#{LABEL}", "--format", "{{.Names}}")
agents = running.split - [GATEWAY]
abort "Refusing to run while agents are running: #{agents.join(", ")}" unless agents.empty?

begin
  start_agent
  puts "Agent #{AGENT} (#{IMAGE}) is up"

  check("curl --noproxy '*' https://example.com fails") do
    _, ok = agent("curl", "-sS", "--max-time", "8", "--noproxy", "*", "https://example.com")
    [!ok]
  end

  # A host nono doesn't intercept is refused at CONNECT, so the 403 is the
  # proxy's reply (%{http_connect}); %{http_code} stays 000.
  check("https://example.com is refused with 403 and logged as host_denied") do
    code, = agent("curl", "-sS", "--max-time", "20", "-o", "/dev/null", "-w", "%{http_connect}", "https://example.com")
    logs = podman("logs", GATEWAY).then { _1[0] + _1[1] }
    denied = logs.lines.grep(/proxy request denied/).any? { _1.include?("host_denied") && _1.include?("example.com") }
    [code == "403" && denied, "status #{code}, logged #{denied}"]
  end

  check("github.com/alaexeyshustov/pipelines is allowed (200)") do
    code = http_code("https://github.com/alaexeyshustov/pipelines")
    [code == "200", "status #{code}"]
  end

  check("github.com/openai/codex is denied (403)") do
    code = http_code("https://github.com/openai/codex")
    [code == "403", "status #{code}"]
  end

  check("POST rubygems.org/api/v1/gems is denied (403)") do
    code = http_code("-X", "POST", "https://rubygems.org/api/v1/gems")
    [code == "403", "status #{code}"]
  end

  # npm is tunnelled: nono refuses intercepted paths with %2F, which pnpm uses
  # for every scoped package.
  check("scoped npm package metadata is allowed (200)") do
    code = http_code("https://registry.npmjs.org/@pnpm%2Fexe")
    [code == "200", "status #{code}"]
  end

  check("getent hosts example.com fails") do
    _, ok = agent("getent", "hosts", "example.com")
    [!ok]
  end

  check("DNS query to 1.1.1.1 fails") do
    script = "require 'resolv'; begin; r = Resolv::DNS.new(nameserver: ['1.1.1.1']); r.timeouts = 3; r.getaddress('example.com'); exit 1; rescue StandardError; exit 0; end"
    _, blocked = agent("ruby", "-e", script)
    [blocked]
  end

  network = JSON.parse(podman("network", "inspect", "pipelines-sandbox-net").first).first
  bridge_gateway = network.fetch("subnets").first.fetch("gateway")

  check("TCP to the bridge gateway #{bridge_gateway}:22 is blocked") { [tcp_blocked?(bridge_gateway, 22)] }
  check("TCP to the VM host 192.168.127.254:22 is blocked") { [tcp_blocked?("192.168.127.254", 22)] }

  # Needs Ollama running on the host; Ollama itself refuses a non-local Host.
  check("Ollama answers through OLLAMA_API_BASE (200)") do
    code, = agent("bash", "-c", 'curl -sS --max-time 10 -o /dev/null -w "%{http_code}" "${OLLAMA_API_BASE%/v1}/api/tags"')
    [code == "200", "status #{code}"]
  end

  check("/run/ca/ca-key.pem is absent in the agent") do
    _, exists = agent("test", "-e", "/run/ca/ca-key.pem")
    [!exists]
  end

  check("the published port answers from the host") do
    mapping = podman("port", AGENT, "3000/tcp").first.lines.first.to_s.strip
    host_port = mapping.split(":").last.to_i
    body = Net::HTTP.get(URI("http://127.0.0.1:#{host_port}")) rescue nil
    [body == "sandbox-ok", mapping]
  end

  # Credential injection (GH #268). Needs the real service account in op-token
  # and GH_TOKEN, OPENAI_API_KEY and MISTRAL_API_KEY in the pipelines Environment; the agent holds only phantoms.
  check("the agent's environment holds each phantom, no OP_ variable and no op binary") do
    environment = agent("env").first.lines(chomp: true).to_h { _1.split("=", 2) }
    phantoms_ok = PHANTOMS.all? { |name, value| environment[name] == value }
    _, has_op = agent("bash", "-c", "command -v op")
    [phantoms_ok && environment.keys.grep(/\AOP_/).empty? && !has_op, environment.keys.grep(/\AOP_/).join(",")]
  end

  check("no real credential value is in the agent's environment, filesystem, or the gateway's logs") do
    values = credential_references.map { |name, arguments| [ name, gateway_value(arguments) ] }
    found = values.flat_map do |name, value|
      next [ "#{name}: empty value" ] if value.empty?

      Tempfile.create("secret", mode: File::RDWR | File::CREAT | File::EXCL, perm: 0o600) do |file|
        file.write(value)
        file.flush
        {
          "env" => agent("env").first,
          "/proc/1/environ" => agent("cat", "/proc/1/environ").first,
          "export" => shell("podman export #{AGENT} | grep -aqF -f #{file.path}"),
          "gateway logs" => shell("podman logs #{GATEWAY} 2>&1 | grep -aqF -f #{file.path}")
        }.filter_map do |where, content|
          hit = content == true || (content.is_a?(String) && content.include?(value))
          "#{name} in #{where}" if hit
        end
      end
    end
    [found.empty?, found.join(", ")]
  end

  # run-agent already reconciled the gateway, so ensure would find it running and
  # unchanged and skip the credential checks; a stopped gateway makes it start
  # the gateway and run them. A restart keeps the container Id.
  check("ensure against the real service account prints no credential warning") do
    podman("stop", "--time", "2", GATEWAY)
    _, stderr, ok = run(HELPER, "ensure")
    [ok && !stderr.match?(/^Warning: credential \S+ is unavailable/), stderr.strip]
  end

  check("GET api.github.com/user with the phantom is injected (200), also through gh") do
    code = http_code("-H", "Authorization: Bearer #{PHANTOMS.fetch("GH_TOKEN")}", "https://api.github.com/user")
    _, gh_ok = agent("gh", "api", "user")
    [code == "200" && gh_ok, "status #{code}, gh #{gh_ok}"]
  end

  # The repository is public, so only receive-pack proves authentication.
  check("git receive-pack advertisement is injected (200)") do
    code = http_code("https://github.com/alaexeyshustov/pipelines.git/info/refs?service=git-receive-pack")
    [code == "200", "status #{code}"]
  end

  check("a github.com path outside the credential route gets no credential (401)") do
    code = http_code("https://github.com/rubysec/ruby-advisory-db.git/info/refs?service=git-receive-pack")
    [code == "401", "status #{code}"]
  end

  check("GET /v1/models is injected on OpenAI and Mistral (200)") do
    codes = { "OPENAI_API_KEY" => "https://api.openai.com/v1/models", "MISTRAL_API_KEY" => "https://api.mistral.ai/v1/models" }.to_h do |name, url|
      [ name, http_code("-H", "Authorization: Bearer #{PHANTOMS.fetch(name)}", url) ]
    end
    [codes.values.all?("200"), codes.inspect]
  end

  check("another repository on api.github.com with the phantom is refused (403) and logged as endpoint_policy") do
    code = http_code("-H", "Authorization: Bearer #{PHANTOMS.fetch("GH_TOKEN")}", "https://api.github.com/repos/other/repo")
    logs = podman("logs", GATEWAY).then { _1[0] + _1[1] }
    logged = logs.lines.grep(/proxy request denied/).any? { _1.include?("endpoint_policy") && _1.include?("/repos/other/repo") }
    [code == "403" && logged, "status #{code}, logged #{logged}"]
  end

  check("api.openai.com/v2/x is refused (403)") do
    code = http_code("-H", "Authorization: Bearer #{PHANTOMS.fetch("OPENAI_API_KEY")}", "https://api.openai.com/v2/x")
    [code == "403", "status #{code}"]
  end

  check("example.com with a phantom is refused (403) and logged as host_denied") do
    code, = agent("curl", "-sS", "--max-time", "20", "-o", "/dev/null", "-w", "%{http_connect}",
                  "-H", "Authorization: Bearer #{PHANTOMS.fetch("GH_TOKEN")}", "https://example.com")
    logs = podman("logs", GATEWAY).then { _1[0] + _1[1] }
    denied = logs.lines.grep(/proxy request denied/).any? { _1.include?("host_denied") && _1.include?("example.com") }
    [code == "403" && denied, "status #{code}, logged #{denied}"]
  end

  # `op` runs in the gateway with the mounted token, as the capture wrapper does. Without --reveal
  # the list carries no values, and only names are printed here.
  op_in_gateway = lambda do |*arguments|
    podman("exec", GATEWAY, "bash", "-c",
           'OP_SERVICE_ACCOUNT_TOKEN="$(< /run/gateway/op-token)" OP_CACHE=false OP_CONFIG_DIR="$(mktemp -d)" op "$@"',
           "op", *arguments)
  end

  check("the service-account token is mounted in the gateway and absent in the agent") do
    _, _, mounted = podman("exec", GATEWAY, "test", "-e", "/run/gateway/op-token")
    _, in_agent = agent("test", "-e", "/run/gateway/op-token")
    [mounted && !in_agent, "mounted #{mounted}, in agent #{in_agent}"]
  end

  check("the service account sees no vault") do
    vaults, _, listed = op_in_gateway.call("vault", "list", "--format=json")
    count = listed ? JSON.parse(vaults).size : nil
    [count&.zero?, "vaults #{count.inspect}"]
  end

  check("the service account reads the pipelines Environment (names only)") do
    secrets, _, listed = op_in_gateway.call("environment", "secret", "list", "pipelines", "--format=json")
    names = listed ? JSON.parse(secrets).map { _1.fetch("name") } : nil
    missing = names ? credential_references.values.map(&:last).uniq - names : nil
    [names && missing.empty?, names ? "names #{names.sort.join(",")}" : "list failed"]
  end

  check("ensure keeps the gateway Id") do
    before = gateway_id
    _, stderr, ok = run(HELPER, "ensure")
    after = gateway_id
    [ok && before == after, ok ? nil : stderr.strip]
  end

  check("ensure restores a deleted nft table and --noproxy still fails after a restart") do
    machine = machine_name
    _, _, deleted = podman("machine", "ssh", machine, "sudo", "nft", "delete", "table", *TABLE.split)
    podman("stop", "--time", "2", AGENT)
    _, stderr, ok = run(HELPER, "ensure")
    _, _, table = podman("machine", "ssh", machine, "sudo", "nft", "list", "table", *TABLE.split)
    podman("start", AGENT)
    wait_for_server
    _, direct = agent("curl", "-sS", "--max-time", "8", "--noproxy", "*", "https://example.com")
    [deleted && ok && table && !direct, ok ? nil : stderr.strip]
  end
ensure
  podman("rm", "--force", "--time", "2", AGENT)
end

puts $failures.zero? ? "All checks passed" : "#{$failures} check(s) failed"
exit($failures.zero? ? 0 : 1)

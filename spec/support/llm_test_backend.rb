require "net/http"
require "json"
require "uri"

module LlmTestBackend
  # Every ENV var LlmModels reads; spec/lib/llm_models_spec.rb fails when they drift.
  ROUTED_MODEL_VARS = %w[EMAILS_AGENT_MODEL RECORDS_AGENT_MODEL EVALUATION_LLM_MODEL JUDGE_LLM_MODEL].freeze
  BLANKED_MODEL_VARS = %w[EVALUATION_FALLBACK_MODELS].freeze
  # Already served by Ollama (embeddings, ADR 0014), so nothing to route.
  LOCAL_MODEL_VARS = %w[EMBEDDING_MODEL].freeze
  HOSTED_LLM_HOSTS = %w[api.openai.com api.mistral.ai api.anthropic.com generativelanguage.googleapis.com openrouter.ai].freeze
  # Default mode never reaches a real Ollama: unstubbed requests to this host fail in WebMock.
  OFFLINE_API_BASE = "http://ollama.test/v1".freeze

  class << self
    def ollama? = ENV["LLM_TEST_BACKEND"] == "ollama"

    def live? = ollama? && unavailable_reason.nil?

    def api_base = ollama? ? ENV.fetch("OLLAMA_API_BASE", "http://localhost:11434/v1") : OFFLINE_API_BASE

    def model_id = ENV.fetch("OLLAMA_TEST_MODEL", "qwen3")

    def model = "ollama/#{model_id}"

    def model_for(recorded) = ollama? ? model : recorded

    def completions_url_for(hosted) = ollama? ? "#{api_base.delete_suffix('/')}/chat/completions" : hosted

    def request_model_for(hosted) = ollama? ? model_id : hosted

    def host = URI(api_base).host

    def route_models!
      return unless ollama?

      ROUTED_MODEL_VARS.each { |var| ENV[var] = model }
      BLANKED_MODEL_VARS.each { |var| ENV[var] = "" }
    end

    def hosted_llm_request?(uri) = HOSTED_LLM_HOSTS.include?(URI(uri.to_s).host)

    def unavailable_reason
      return @unavailable_reason if defined?(@unavailable_reason)

      @unavailable_reason = probe
    end

    private

    def probe
      return "Ollama at #{api_base} has no model #{model_id} (ollama pull #{model_id})" unless pulled?

      structured_output_gap
    rescue StandardError => e
      "Ollama unreachable at #{api_base} (#{e.class}: #{e.message})"
    end

    def pulled?
      response = request(:get, "models")
      raise "HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      ids = Array(JSON.parse(response.body)["data"]).pluck("id")
      ids.include?(model_id) || ids.include?("#{model_id}:latest")
    end

    def structured_output_gap
      schema = { type: "object", properties: { ok: { type: "boolean" } }, required: [ "ok" ] }
      response = request(:post, "chat/completions", model: model_id, max_tokens: 1,
                         messages: [ { role: "user", content: "ok?" } ],
                         response_format: { type: "json_schema", json_schema: { name: "probe", schema: } })
      "Ollama model #{model_id} rejects structured output (#{response.body.strip})" unless response.is_a?(Net::HTTPSuccess)
    end

    def request(verb, path, body = nil)
      uri = URI("#{api_base.delete_suffix('/')}/#{path}")
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 2, read_timeout: 120) do |http|
        next http.get(uri.request_uri) if verb == :get

        http.post(uri.request_uri, body.to_json, "Content-Type" => "application/json")
      end
    end
  end
end

RSpec.configure do |config|
  next unless LlmTestBackend.ollama?

  config.filter_run_including :llm

  config.before(:each, :llm) do
    reason = LlmTestBackend.unavailable_reason
    skip "LLM_TEST_BACKEND=ollama: #{reason}" if reason
  end
end

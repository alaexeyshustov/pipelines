RubyLLM.configure do |config|
  config.openai_api_key   = ENV.fetch("OPENAI_API_KEY", "")
  config.mistral_api_key  = ENV.fetch("MISTRAL_API_KEY", "")
  config.gemini_api_key   = ENV.fetch("GEMINI_API_KEY", "")
  # Always configure ollama_api_base because local embeddings need it; ollama_api_key is for proxied setups.
  config.ollama_api_base = ENV.fetch("OLLAMA_API_BASE", "http://localhost:11434/v1")
  config.ollama_api_key  = ENV["OLLAMA_API_KEY"] if ENV["OLLAMA_API_KEY"].present?
  # RubyLLM 2 defaults OpenAI to the Responses API; keep Chat Completions until
  # the request formats (and recorded cassettes) are migrated.
  config.openai_protocol = :chat_completions

  # Timeouts in seconds, overridable per deploy (docs/local_models.md). A timeout raises RubyLLM::ConnectionError
  # (timeout? true): RubyLLM retries it on the same model up to max_retries times, then a fallback model or the
  # job's transport retry takes over. Nothing streams, so stream_idle_timeout stays unset.
  # - connect: a down provider or Ollama box fails fast instead of holding the whole request_timeout.
  # - request: whole request; raise it for a local model with a slow cold load.
  # - max_run_time: a persisted chat's run without progress for this long counts as crashed and is resumed
  #   elsewhere. Every attempt of one request can take request_timeout, so it must outlast all of them.
  config.connect_timeout = Integer(ENV.fetch("RUBYLLM_CONNECT_TIMEOUT", 10))
  config.request_timeout = Integer(ENV.fetch("RUBYLLM_REQUEST_TIMEOUT", 300))
  config.max_run_time = Integer(ENV.fetch("RUBYLLM_MAX_RUN_TIME") { (config.request_timeout * (config.max_retries + 1)) + 60 })
end

# Callers that evaluate at class-load time (agent `model` DSL, DEFAULT_MODEL
# constants in services/jobs) cache the resolved value — a restart or class
# reload is required for those callers to pick up changes.
#
# EVALUATION_LLM_MODEL and JUDGE_LLM_MODEL pre-date this module and are kept
# for backwards compatibility; new vars follow <SUBJECT>_AGENT_MODEL.
module LlmModels
  # Only a local provider slug (e.g. "ollama/qwen3") counts as a prefix: the registry holds hosted OpenRouter ids
  # like "anthropic/claude-haiku-4.5" that must keep resolving as bare ids, and local models may share ids with
  # other providers or not yet be synced. Checking locality rather than registry membership keeps stored ids
  # independent of the next models sync. Helpers pass `assume_model_exists: local?` because persisted Chat records
  # otherwise look the model up in the registry even for a local provider.
  ModelRef = Data.define(:model, :provider) do
    def self.parse(value)
      id = value.to_s.strip
      slug, model = id.split("/", 2)
      provider = slug.to_s.to_sym
      return new(model: id, provider: nil) if model.blank? || !RubyLLM::Provider.providers[provider]&.local?

      new(model:, provider:)
    end

    def self.id_for(model_id, provider)
      RubyLLM::Provider.providers[provider.to_s.to_sym]&.local? ? "#{provider}/#{model_id}" : model_id
    end

    def local? = !provider.nil?

    def declare_on(agent_class) = agent_class.model(model, provider:, assume_model_exists: local?)

    # Agent#with_model returns its chat, so return the agent explicitly.
    def apply_to(agent)
      agent.with_model(model, provider:, assume_model_exists: local?)
      agent
    end

    def chat_options = { model:, provider:, assume_model_exists: local? }

    # Chat#with_fallbacks takes bare ids; a pinned fallback needs a Fallback target carrying the provider.
    def fallback = provider ? RubyLLM::Fallback.new(id: model, provider:) : model
  end

  class << self
    def ref(value) = ModelRef.parse(value)

    def emails_agent  = Setting.fetch("emails_agent_model")   || ENV.fetch("EMAILS_AGENT_MODEL",  "mistral-large-latest")
    def records_agent = Setting.fetch("records_agent_model")  || ENV.fetch("RECORDS_AGENT_MODEL", "gpt-5.1")
    def evaluation    = Setting.fetch("evaluation_llm_model") || ENV.fetch("EVALUATION_LLM_MODEL", "gpt-5.4")

    # A different provider than `evaluation` so a provider outage is survivable (RubyLLM Chat#with_fallbacks).
    # No default for a local evaluation model: an offline run must not fall back to a hosted provider.
    def evaluation_fallbacks
      default = ref(evaluation).local? ? "" : "mistral-large-latest"
      raw = Setting.fetch("evaluation_fallback_models") || ENV.fetch("EVALUATION_FALLBACK_MODELS", default)
      raw.to_s.split(",").map(&:strip).compact_blank
    end

    # Must be a RubyLLM `judgment` model (gpt-6-luna; jev-latest is the fallback, see Evaluation::Judge::ModelChoice).
    def judge         = Setting.fetch("judge_llm_model")      || ENV.fetch("JUDGE_LLM_MODEL",     "gpt-6-luna")

    # Must produce Embeddings::Client::DIMENSIONS-sized vectors (ADR 0014).
    def embedding_ref = ref(Setting.fetch("embedding_model") || ENV.fetch("EMBEDDING_MODEL", "ollama/qwen3-embedding:0.6b"))

    # The name embedding vectors are stored under: the model without its provider prefix, so pinning a provider keeps
    # existing vectors. Switching the model leaves existing records unembedded under the new one.
    def embedding     = embedding_ref.model
  end
end

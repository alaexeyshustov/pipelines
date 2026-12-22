module Evaluation
  module Judge
    # Old experiments may carry a plain chat model that cannot judge, so fall back to a judgment-capable model.
    # The OpenAI judge path uses the Decisions endpoint, independent of `openai_protocol = :chat_completions`.
    class ModelChoice
      def self.call(preferred)
        candidates = [ preferred, LlmModels.judge, RubyLLM.config.default_judgment_model ].filter_map(&:presence)
        candidates.find { |id| judgment_model?(id) } || candidates.last.to_s
      end

      # A local model ("ollama/<id>") qualifies only once a registry sync recorded Ollama's `decision` capability.
      def self.judgment_model?(id)
        ref = LlmModels.ref(id)
        model = RubyLLM.models.find(ref.model, provider: ref.provider)
        # gpt-6-luna is registered as type :chat with the `judgment` capability; jev-* have type :judgment.
        model.type == :judgment || model.capabilities.include?("judgment")
      rescue RubyLLM::ModelNotFoundError
        false
      end
      private_class_method :judgment_model?
    end
  end
end

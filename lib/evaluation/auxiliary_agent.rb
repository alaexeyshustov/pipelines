module Evaluation
  class AuxiliaryAgent < ::RubyLLM::Agent
    LlmModels.ref(LlmModels.evaluation).declare_on(self)
    fallback_refs = LlmModels.evaluation_fallbacks.map { |id| LlmModels.ref(id).fallback }
    fallbacks(*fallback_refs) if fallback_refs.any?
  end
end

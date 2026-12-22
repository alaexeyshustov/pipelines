module Evaluation
  # Instantiated once per pipeline run so memoized lookups (including nil) never go stale across runs.
  class ActivePromptResolver
    def initialize
      @cache = {}
    end

    def call(agent_class)
      return @cache[agent_class] if @cache.key?(agent_class)

      @cache[agent_class] = Evaluation::Prompt.active_for_agent(agent_class)&.system_prompt
    end
  end
end

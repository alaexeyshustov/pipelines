module Evaluation
  # Asks the LLM for a draft input schema from the agent's effective prompt. Persists nothing.
  class SchemaDrafter
    def self.call(agent_name)
      new(agent_name).call
    end

    def initialize(agent_name)
      raise ArgumentError, "agent_name must not be blank" if agent_name.blank?

      @agent_name = agent_name
    end

    def call
      parsed = JSON.parse(SchemaDraftAgent.new.ask("Agent instructions:\n\n#{system_prompt!}").content.to_s)
      raise ArgumentError, "Schema draft for agent #{@agent_name} is not a JSON object" unless parsed.is_a?(Hash)

      parsed
    rescue JSON::ParserError => e
      raise ArgumentError, "Schema draft returned invalid JSON for agent #{@agent_name}: #{e.message}"
    end

    private

    def system_prompt!
      prompt = Prompt.effective_system_prompt_for(@agent_name)
      raise ArgumentError, "No prompt found for agent: #{@agent_name}" if prompt.nil?

      prompt
    end
  end
end

module Evaluation
  class AgentDefaultPrompt < Data.define(:system_prompt, :user_prompt)
    def label = "Agent default"
  end
end

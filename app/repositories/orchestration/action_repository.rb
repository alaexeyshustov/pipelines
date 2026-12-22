module Orchestration
  module ActionRepository
    def self.first_for_agent(agent) = Action.where(kind: :agent, agent_id: agent.id).first
  end
end

module Orchestration
  # Action reads for building an agent outside a pipeline run (SamplingGateway).
  module ActionRepository
    # The first agent action that runs +agent+, or nil.
    def self.first_for_agent(agent) = Action.where(kind: :agent, agent_id: agent.id).first
  end
end

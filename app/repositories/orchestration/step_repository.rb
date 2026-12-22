module Orchestration
  module StepRepository
    def self.output_keys(step) = step.step_actions.pluck(:output_key)

    def self.update_input_mapping(step_action, input_mapping) = step_action.update!(input_mapping:)
  end
end

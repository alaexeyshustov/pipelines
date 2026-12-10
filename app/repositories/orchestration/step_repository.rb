module Orchestration
  # Step and StepAction reads and writes for editing a pipeline (OutputKeyDeriver, InputMappingUpdater).
  module StepRepository
    def self.output_keys(step) = step.step_actions.pluck(:output_key)

    def self.update_input_mapping(step_action, input_mapping) = step_action.update!(input_mapping:)
  end
end

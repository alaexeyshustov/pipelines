module Orchestration
  # The ActionRuns of one pipeline run, one per step action. A fresh run creates them; a resumed run keeps the
  # completed ones (their outputs feed later steps) and resets every other one in place, so there is never a
  # second row for the same (pipeline_run, step_action).
  class StepActionRuns
    include SteepHacks

    RESET_ATTRIBUTES = {
      status: "pending", output: nil, error: nil, error_details: nil, chat_id: nil, agent_snapshot: nil,
      started_at: nil, finished_at: nil
    }.freeze

    def initialize(pipeline_run)
      @pipeline_run = pipeline_run
    end

    # The step's ActionRuns in step action order: completed ones as they are, the rest pending and empty.
    def prepare(step)
      step.step_actions.to_a.map do |step_action|
        action_run = existing[step_action.id]
        next create(step_action) unless action_run

        # The step's own StepAction (already loaded with its action) replaces a second copy of it.
        action_run.association(:step_action).target = step_action
        action_run.status == "completed" ? action_run : reset(action_run)
      end # : Array[ActionRun]
    end

    # Fills the input of a pending ActionRun from the outputs so far; an unresolvable mapping fails the ActionRun.
    def resolve_input(action_run, previous_outputs)
      resolved = InputMappingResolver.new(
        input_mapping: action_run.step_action.input_mapping || empty_object,
        previous_outputs: previous_outputs
      ).resolve
      action_run.update!(input: resolved)
    rescue InputMappingResolver::UnknownOutputKey, InputMappingResolver::MissingPath => e
      action_run.update!(status: "failed", error: e.message, finished_at: Time.current)
    end

    private

    # Loaded once for the whole run, whatever the number of steps.
    def existing
      @existing ||= @pipeline_run.action_runs.index_by(&:step_action_id)
    end

    def create(step_action)
      empty_input = empty_object # : json_object
      action_run = @pipeline_run.action_runs.create!(step_action: step_action, status: "pending", input: empty_input) # : ActionRun
      existing[step_action.id] = action_run
    end

    def reset(action_run)
      empty_input = empty_object # : json_object
      action_run.update!(**RESET_ATTRIBUTES, input: empty_input)
      action_run
    end
  end
end

module Orchestration
  # The ActionRuns of one pipeline run, one per step action. A fresh run creates them; a resumed run keeps the
  # completed ones (their outputs feed later steps) and resets every other one in place, so there is never a
  # second row for the same (pipeline_run, step_action).
  class StepActionRuns
    include SteepHacks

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
      ActionRunRepository.assign_input(action_run, resolved)
    rescue InputMappingResolver::UnknownOutputKey, InputMappingResolver::MissingPath => e
      ActionRunRepository.mark_failed(action_run, e.message)
    end

    private

    # Loaded once for the whole run, whatever the number of steps.
    def existing
      @existing ||= @pipeline_run.action_runs.index_by(&:step_action_id)
    end

    def create(step_action)
      existing[step_action.id] = ActionRunRepository.create_pending(@pipeline_run, step_action)
    end

    def reset(action_run)
      ActionRunRepository.reset(action_run)
      action_run
    end
  end
end

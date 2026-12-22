module Orchestration
  class StepsRunListComponent < ViewComponent::Base
    include SteepHacks

    def initialize(pipeline:, run:, action_runs_by_step:, usage_by_step: {})
      @pipeline            = pipeline
      @run                 = run
      @action_runs_by_step = action_runs_by_step
      @usage_by_step       = usage_by_step
      @steps_with_action_runs = compute_steps_with_action_runs
    end

    private

    # What a step can read before any of this run's own steps: the source chain's outputs and the initial input.
    def seed_outputs
      Orchestration::UpstreamOutputs.for(@run.source_run).merge({ "_initial" => @run.initial_input }.compact)
    end

    def in_run?(step)
      !@run.single_step? || @run.target_step_id == step.id
    end

    def compute_steps_with_action_runs
      accumulated_outputs = seed_outputs

      @pipeline.steps.map do |step|
        available_outputs = accumulated_outputs.dup
        action_runs       = @action_runs_by_step.fetch(step.id, [])
        action_runs.each { |ar| accumulated_outputs[ar.step_action.output_key] = ar.output || empty_object }
        step_entry(step, action_runs, available_outputs)
      end
    end

    def step_entry(step, action_runs, available_outputs)
      {
        step:           step,
        action_runs:    action_runs,
        derived_status: Orchestration::Step.derive_status(action_runs),
        in_run:         in_run?(step),
        available_outputs: available_outputs,
        usage:          @usage_by_step[step.id]
      }
    end
  end
end

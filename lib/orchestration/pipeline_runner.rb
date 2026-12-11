module Orchestration
  class PipelineRunner
    include SteepHacks

    # `prompt_resolver:` accepts the PromptResolver port as a class/factory (the
    # default) or an already-built instance. Resolver classes MUST be
    # instance-based (respond to `.new`, and the instance to `#call`) rather than
    # `.call`-class-singletons, because the resolver carries per-run cache state a
    # stateless singleton could not hold -- this is why this seam intentionally
    # deviates from the house `.call`-singleton service convention.
    def initialize(pipeline_run, prompt_resolver: Orchestration.prompt_resolver)
      @pipeline_run = pipeline_run
      @prompt_resolver = prompt_resolver.respond_to?(:new) ? prompt_resolver.new : prompt_resolver # steep:ignore
      raise ArgumentError, "prompt_resolver must respond to #call" unless @prompt_resolver.respond_to?(:call) # steep:ignore
    end

    def run
      PipelineRunRepository.mark_running(@pipeline_run)
      previous_outputs = build_initial_outputs
      process_steps(previous_outputs)
    end

    private

    def build_initial_outputs
      initial_input = @pipeline_run.initial_input
      initial_input.nil? ? Hash.new : { "_initial" => initial_input }
    end

    def process_steps(previous_outputs)
      steps = PipelineRepository.enabled_steps(@pipeline_run.pipeline)
      completed = steps.each do |step|
        beat
        action_runs = run_step(step, previous_outputs)
        beat
        break if handle_step_failure(action_runs)
        accumulate_step_outputs(action_runs, previous_outputs)
      end
      PipelineRunRepository.mark_completed(@pipeline_run) if completed
    end

    # Tells the run it is alive; an in-progress run without a recent beat is stale (PipelineRun.blocking).
    def beat
      PipelineRunRepository.beat(@pipeline_run)
    end

    def handle_step_failure(action_runs)
      failed_run = action_runs.find { |ar| ar.status == "failed" }
      return false unless failed_run

      PipelineRunRepository.mark_failed(@pipeline_run, failed_run.error)
      # Equivalent mutant: dropping this `true` is undetectable. mark_failed returns update!'s
      # true on success (raising otherwise), so the explicit result is redundant.
      true
    end

    def accumulate_step_outputs(action_runs, previous_outputs)
      action_runs.each do |ar|
        previous_outputs[ar.step_action.output_key] = ar.output || empty_object
      end
    end

    def run_step(step, previous_outputs)
      action_runs = prepare_action_runs(step, previous_outputs)
      unless action_runs.any? { |ar| ar.status == "failed" }
        runnable = action_runs.select { |ar| ar.status == "pending" }
        run_actions_in_parallel(runnable) if runnable.any?
      end
      ActionRunRepository.reload_all(action_runs)
    end

    def prepare_action_runs(step, previous_outputs)
      step.step_actions.to_a.map do |step_action|
        action_run = ActionRunRepository.create_pending(@pipeline_run, step_action)
        resolve_action_input(action_run, step_action, previous_outputs)
        action_run
      end # : Array[ActionRun]
    end

    def resolve_action_input(action_run, step_action, previous_outputs)
      resolved = InputMappingResolver.new(
        input_mapping: step_action.input_mapping || empty_object,
        previous_outputs: previous_outputs
      ).resolve
      ActionRunRepository.assign_input(action_run, resolved)
    rescue InputMappingResolver::UnknownOutputKey, InputMappingResolver::MissingPath => e
      ActionRunRepository.mark_failed(action_run, e.message)
    end

    def run_actions_in_parallel(action_runs)
      Async::Helpers.with_semaphore(concurrency: 10, items: action_runs) do |action_run|
        execute_action(action_run)
      end
    end

    # Runs in an Async task, a new fiber, and CurrentAttributes are isolated per fiber, so the run is made current here.
    def execute_action(action_run)
      Orchestration::Current.set(pipeline_run: @pipeline_run) do
        ActionExecutor.new(action_run:, pipeline_run: @pipeline_run, prompt_resolver: @prompt_resolver).call
      end
    end
  end
end

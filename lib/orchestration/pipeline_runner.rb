module Orchestration
  class PipelineRunner
    include SteepHacks

    # Another worker holds the run; the job retries once the claim could have gone stale.
    class Busy < StandardError; end

    # This worker's claim was taken over (it looked dead to the others); it must stop without writing the run.
    class Superseded < StandardError; end

    # `prompt_resolver:` accepts the PromptResolver port as a class/factory (the
    # default) or an already-built instance. Resolver classes MUST be
    # instance-based (respond to `.new`, and the instance to `#call`) rather than
    # `.call`-class-singletons, because the resolver carries per-run cache state a
    # stateless singleton could not hold -- this is why this seam intentionally
    # deviates from the house `.call`-singleton service convention.
    def initialize(pipeline_run, prompt_resolver: Orchestration.prompt_resolver)
      @pipeline_run = pipeline_run
      @step_action_runs = StepActionRuns.new(pipeline_run)
      @prompt_resolver = prompt_resolver.respond_to?(:new) ? prompt_resolver.new : prompt_resolver # steep:ignore
      raise ArgumentError, "prompt_resolver must respond to #call" unless @prompt_resolver.respond_to?(:call) # steep:ignore
    end

    def run
      @claim_token = PipelineRunRepository.claim(@pipeline_run)
      return skip_unclaimed unless @claim_token

      run_claimed
    end

    private

    # An error that escapes the claimed run would leave it looking alive until the sweep; fail it now and re-raise.
    def run_claimed
      PipelineRunRepository.reload(@pipeline_run)
      UsageWorkflow.run(@pipeline_run) { process_steps(build_initial_outputs) }
    rescue Superseded
      raise
    rescue StandardError => e
      fail_owned_run(e)
      raise
    end

    # Fails the run and its active action runs together, but only while this worker still owns the run. A failure of
    # this write is logged: the original error matters more, and the sweep catches the run later.
    def fail_owned_run(error)
      message = error.message.presence ? "#{error.class}: #{error.message}" : error.class.name.to_s
      ApplicationRepository.transaction do
        if PipelineRunRepository.mark_failed(@pipeline_run, @claim_token, message)
          ActionRunRepository.fail_active([ @pipeline_run.id ], message)
        end
      end
    rescue ApplicationRepository::Error => e
      Rails.logger.warn("PipelineRun #{@pipeline_run.id}: could not record failure (#{e.class}: #{e.message})")
    end

    # A finished run is a no-op; a live one is busy; a stale one that another run of the pipeline blocks is dropped.
    def skip_unclaimed
      PipelineRunRepository.reload(@pipeline_run)
      return if PipelineRun::TERMINAL_STATUSES.include?(@pipeline_run.status)

      raise Busy, "pipeline run #{@pipeline_run.id} is being processed" unless @pipeline_run.stale?
    end

    def build_initial_outputs
      initial_input = @pipeline_run.initial_input
      initial = initial_input.nil? ? Hash.new : { "_initial" => initial_input }
      UpstreamOutputs.for(@pipeline_run.source_run).merge(initial)
    end

    # The target step alone for a single-step run, else every enabled step.
    def steps_to_run
      target = @pipeline_run.target_step
      target ? [ PipelineRepository.step_with_actions(target) ] : PipelineRepository.enabled_steps(@pipeline_run.pipeline)
    end

    def process_steps(previous_outputs)
      steps = steps_to_run
      finished = steps.all? { |step| process_step(step, previous_outputs) }
      ensure_owned!(PipelineRunRepository.mark_completed(@pipeline_run, @claim_token)) if finished
    end

    # False when the step failed. A step finished by an earlier attempt is not executed again; its outputs still
    # feed the later steps.
    def process_step(step, previous_outputs)
      UsageWorkflow.step(step) { run_step_once(step, previous_outputs) }
    end

    def run_step_once(step, previous_outputs)
      action_runs = @step_action_runs.prepare(step)
      unless action_runs.all? { |ar| ar.status == "completed" }
        beat
        action_runs = run_step(action_runs, previous_outputs)
        beat
        return false if handle_step_failure(action_runs)
      end
      accumulate_step_outputs(action_runs, previous_outputs)
      true
    end

    # Tells the run it is alive; an in-progress run without a recent beat is stale (PipelineRun.blocking).
    def beat
      ensure_owned!(PipelineRunRepository.beat(@pipeline_run, @claim_token))
    end

    # A run write applies only while this worker still owns the run; otherwise it was taken over and must not touch
    # it any more.
    def ensure_owned!(written)
      raise Superseded, "pipeline run #{@pipeline_run.id} was taken over" unless written
    end

    def handle_step_failure(action_runs)
      failed_run = action_runs.find { |ar| ar.status == "failed" }
      return false unless failed_run

      ensure_owned!(PipelineRunRepository.mark_failed(@pipeline_run, @claim_token, failed_run.error))
      true
    end

    def accumulate_step_outputs(action_runs, previous_outputs)
      action_runs.each do |ar|
        previous_outputs[ar.step_action.output_key] = ar.output || empty_object
      end
    end

    def run_step(action_runs, previous_outputs)
      action_runs.each { |ar| @step_action_runs.resolve_input(ar, previous_outputs) if ar.status == "pending" }
      unless action_runs.any? { |ar| ar.status == "failed" }
        runnable = action_runs.select { |ar| ar.status == "pending" }
        run_actions_in_parallel(runnable) if runnable.any?
      end
      ActionRunRepository.reload_all(action_runs)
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

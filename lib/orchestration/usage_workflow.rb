module Orchestration
  # Attributes every RubyLLM call made inside a pipeline run to a RubyLLM workflow (ruby_llm_usages.workflow_id /
  # workflow_step_id), so cost and tokens can be summed per run and per step (see PipelineRunUsageQuery).
  #
  # One workflow per run (a resumed run reuses its id, so attempts add up) and one workflow step per pipeline step.
  # Parallel actions run in child fibers, which inherit the step context. The workflow lives in Fiber storage, so
  # `step` needs no argument threaded through the runner. Errors (Busy, Superseded) pass through unchanged.
  module UsageWorkflow
    FIBER_KEY = :orchestration_usage_workflow

    module_function

    def run(pipeline_run, &)
      RubyLLM.workflow("Pipeline #{pipeline_run.pipeline.name}", id: run_id(pipeline_run)) { |workflow| remember(workflow, &) }
    end

    def step(step, &)
      workflow = Fiber[FIBER_KEY]
      return yield unless workflow

      workflow.step(step.name, id: step_id(step), &)
    end

    def remember(workflow)
      previous = Fiber[FIBER_KEY]
      Fiber[FIBER_KEY] = workflow
      yield
    ensure
      Fiber[FIBER_KEY] = previous
    end
    private_class_method :remember

    def run_id(pipeline_run) = run_id_for(pipeline_run.id)

    def step_id(step) = step_id_for(step.id)

    def run_id_for(pipeline_run_id) = "pipeline-run-#{pipeline_run_id}"

    def step_id_for(step_id) = "step-#{step_id}"
  end
end

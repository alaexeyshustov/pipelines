module Orchestration
  class StepsListComponent < ViewComponent::Base
    def initialize(pipeline:, steps:, actions:)
      @pipeline = pipeline
      @steps    = steps
      @actions  = actions
      @startable_step_ids = startable_step_ids
      @first_enabled_step_id = @steps.find(&:enabled?)&.id
      @upstream_schemas_per_step  = compute_upstream_schemas_per_step
      @validator_results_per_step = compute_validator_results_per_step
    end

    # What a collection render hands each step: whether it is the first or the last one.
    def iteration_for(index)
      iteration = ActionView::PartialIteration.new(@steps.size)
      index.times { iteration.iterate! }
      iteration
    end

    private

    # Asked once for the whole list; none while a run is in progress, as a new run would be refused.
    def startable_step_ids
      @pipeline.run_in_progress? ? [] : @pipeline.startable_step_ids
    end

    def compute_upstream_schemas_per_step
      seen = { "_initial" => @pipeline.initial_input_schema }
      collector =  Hash.new # : Hash[Integer, json_object]
      @steps.each_with_object(collector) do |step, result|
        result[step.id] = seen.dup
        step.step_actions.sort_by(&:position).each do |sa|
          seen[sa.output_key] = Orchestration::PipelineValidator.output_schema_for(sa.action)
        end
      end
    end

    def compute_validator_results_per_step
      all_results    = Orchestration::PipelineValidator.new(@pipeline).validate
      sa_to_step_map = build_step_action_to_step_map
      group_results_by_step(all_results, sa_to_step_map)
    end

    def build_step_action_to_step_map
      collector = Hash.new # : Hash[Integer, Integer]
      @steps.each_with_object(collector) do |step, map|
        step.step_actions.each { |sa| map[sa.id] = step.id }
      end
    end

    def group_results_by_step(all_results, sa_to_step_map)
      collector = Hash.new { |h, k| h[k] = [] } # : Hash[Integer, Array[Orchestration::ValidatorResult]]
      all_results.each_with_object(collector) do |result, map|
        step_id = sa_to_step_map[result.step_action_id]
        map[step_id] << result if step_id
      end
    end
  end
end

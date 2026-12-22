module Orchestration
  # Only the first action of the first enabled step is consulted because only its input comes from the run form.
  class RunHints
    def self.call(pipeline)
      new(pipeline).call
    end

    def initialize(pipeline)
      @pipeline = pipeline
    end

    def call
      executor = first_executor
      executor.respond_to?(:run_hints) ? executor.run_hints : {} # steep:ignore
    end

    private

    def first_executor
      step = PipelineRepository.enabled_steps(@pipeline).first
      action = step&.step_actions&.min_by { |step_action| step_action.position.to_i }&.action
      ServiceRegistry.lookup(action&.agent_class) unless action&.agent?
    end
  end
end

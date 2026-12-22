module Telemetry
  # Prepended onto RubyLLM::Monitoring::EventSubscriber. Orchestration::UsageWorkflow's workflow events are
  # bookkeeping, and a failed step's exception message would land in the payload (GH #269). The gem has no hook
  # for skipping them.
  module SkipWorkflowEvents
    EVENTS = %w[workflow.ruby_llm workflow_step.ruby_llm].freeze

    def call(event)
      return if EVENTS.include?(event.name)

      super
    end
  end
end

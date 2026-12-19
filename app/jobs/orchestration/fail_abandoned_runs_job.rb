module Orchestration
  # Fails the pipeline runs whose job died without a trace (GH #184), so they stop looking active.
  class FailAbandonedRunsJob < ApplicationJob
    queue_as :default

    def perform
      count = PipelineRunRepository.fail_abandoned
      Rails.logger.info("Orchestration::FailAbandonedRunsJob failed #{count} abandoned pipeline run(s)") if count.positive?
    end
  end
end

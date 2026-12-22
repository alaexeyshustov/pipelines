module Orchestration
  class AllPipelineRunsController < ApplicationController
    def index
      @pagy, @runs = pagy(:offset, Orchestration::PipelineRun.includes(:pipeline, :target_step).recent_first)
      @usage_by_run = Orchestration::PipelineRunUsageQuery.call(run_ids: @runs.map(&:id)).by_run
    end
  end
end

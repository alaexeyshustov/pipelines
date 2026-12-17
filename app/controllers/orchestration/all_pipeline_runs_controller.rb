module Orchestration
  class AllPipelineRunsController < ApplicationController
    def index
      @pagy, @runs = pagy(:offset, Orchestration::PipelineRun.includes(:pipeline, :target_step).recent_first)
    end
  end
end

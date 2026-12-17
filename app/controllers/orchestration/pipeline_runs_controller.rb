module Orchestration
  class PipelineRunsController < ApplicationController
    before_action :set_pipeline
    before_action :set_run, only: %i[show resume destroy]

    def index
      @pagy, @runs = pagy(:offset, @pipeline.pipeline_runs.includes(:target_step).recent_first)
    end

    def show
      @action_runs_by_step = @run.action_runs
        .includes(step_action: :action)
        .order(:id)
        .group_by { |ar| ar.step_action.step_id }
    end

    def resume
      if @run.resume
        PipelineRunJob.perform_later(@run.id)
        redirect_to orchestration_pipeline_pipeline_run_path(@pipeline, @run), notice: "Run resumed."
      else
        redirect_to orchestration_pipeline_pipeline_run_path(@pipeline, @run), alert: @run.errors.full_messages.to_sentence
      end
    end

    def destroy
      if @run.with_lock { @run.deletable? && @run.destroy }
        redirect_to orchestration_pipeline_pipeline_runs_path(@pipeline), notice: "Run deleted."
      else
        redirect_to orchestration_pipeline_pipeline_run_path(@pipeline, @run), alert: "Only unfinished runs can be deleted."
      end
    end

    private

    def set_run
      @run = @pipeline.pipeline_runs.find(params[:id])
    end

    def set_pipeline
      @pipeline = Orchestration::Pipeline.includes(:steps).find(params[:pipeline_id])
    end
  end
end

module Orchestration
  class PipelinesController < ApplicationController
    include JsonParamsParsing

    before_action :set_pipeline, only: [ :show, :edit, :update, :destroy, :run, :toggle, :export ]

    def index
      @pipelines = Orchestration::Pipeline.with_step_counts
    end

    def show
      @steps = @pipeline.steps_with_actions
      @actions = Orchestration::Action.order(:name)
      @latest_run = @pipeline.latest_run
      @run_hints = Orchestration::RunHints.call(@pipeline)
    end
    def new
      @pipeline = Orchestration::Pipeline.new
    end

    def edit
    end
    def create
      @pipeline = Orchestration::Pipeline.new(pipeline_params)
      if @pipeline.save
        redirect_to orchestration_pipeline_path(@pipeline), notice: "Pipeline created."
      else
        render :new, status: :unprocessable_content
      end
    end

    def run
      result = Orchestration::StartPipelineRun.call(pipeline: @pipeline, input: initial_input, target_step: target_step)
      path = orchestration_pipeline_path(@pipeline)

      if result.success?
        redirect_to path, notice: "Pipeline run triggered."
      else
        redirect_to path, alert: result.error&.messages&.first || "Failed to trigger pipeline run."
      end
    end

    def export
      send_json_export([ @pipeline ], "pipeline-#{@pipeline.name.to_s.parameterize.presence || @pipeline.id}.json")
    end

    def export_all
      send_json_export(Orchestration::Pipeline.order(:id).to_a, "pipelines.json")
    end

    def toggle
      @pipeline.update!(enabled: !@pipeline.enabled)
      redirect_back_or_to orchestration_pipeline_path(@pipeline),
                       notice: "Pipeline #{@pipeline.enabled? ? 'enabled' : 'disabled'}."
    end

    def update
      if @pipeline.update(pipeline_params)
        redirect_to orchestration_pipeline_path(@pipeline), notice: "Pipeline updated."
      else
        render :edit, status: :unprocessable_content
      end
    end

    def destroy
      @pipeline.destroy
      redirect_to orchestration_pipelines_path, notice: "Pipeline deleted."
    end

    private

    def initial_input
      raw = params[:initial_input]
      raw.is_a?(ActionController::Parameters) ? raw.to_unsafe_h : {}
    end

    def target_step
      @pipeline.steps.find(params[:step_id]) if params[:step_id].present?
    end

    def send_json_export(pipelines, filename)
      payload = Orchestration::PipelineExporter.call(pipelines)
      send_data JSON.pretty_generate(payload), filename: filename, type: "application/json", disposition: "attachment"
    end

    def set_pipeline
      @pipeline = Orchestration::Pipeline.find(params[:id])
    end

    def pipeline_params
      permitted = params.expect(
        orchestration_pipeline: [ :name, :description, :enabled, :cron_expression, :model, :initial_input_schema ]
      )

      begin
        parse_json_field(permitted, :initial_input_schema)
      rescue JSON::ParserError
        permitted[:initial_input_schema] = nil
      end

      permitted
    end
  end
end

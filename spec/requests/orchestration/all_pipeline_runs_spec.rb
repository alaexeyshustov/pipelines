require "rails_helper"

RSpec.describe "Orchestration::AllPipelineRuns" do
  describe "GET /orchestration/pipeline_runs" do
    it "returns 200 and lists runs across pipelines newest first" do
      pipeline = create(:orchestration_pipeline, name: "My Pipeline")
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed",
             created_at: 2.days.ago)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "running",
             created_at: 1.hour.ago)

      get orchestration_pipeline_runs_path

      expect(response).to have_http_status(:ok)
      expect(response.body.index("Running")).to be < response.body.index("Completed")
    end
  end

  # GH #179
  describe "GET /orchestration/pipeline_runs scope and delete" do
    it "shows the scope and a Delete button for a failed single-step run", :aggregate_failures do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline:, position: 1, name: "Classify")
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed", target_step: step)

      get orchestration_pipeline_runs_path

      expect(response.body).to include("Scope", "Classify")
      expect(Nokogiri::HTML(response.body).css("form[action='#{orchestration_pipeline_pipeline_run_path(pipeline, run)}']")).to be_present
    end
  end
end

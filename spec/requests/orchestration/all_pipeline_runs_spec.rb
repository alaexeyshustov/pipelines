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

  # GH #269
  describe "GET /orchestration/pipeline_runs cost" do
    def usage_queries
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("ruby_llm_usages") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      statements
    end
    it "shows a cost per run across pipelines", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      runs = %w[Alpha Beta Gamma].index_with do |name|
        create(:orchestration_pipeline_run, pipeline: create(:orchestration_pipeline, name:), status: "completed")
      end
      RubyLLM::ActiveRecord::Usage.create!(operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded",
                                           input_tokens: 10, output_tokens: 5, total_cost: 0.0123,
                                           workflow_id: "pipeline-run-#{runs["Beta"].id}")

      get orchestration_pipeline_runs_path

      rows = Nokogiri::HTML(response.body).css("tbody tr").to_h { |row| [ runs.keys.find { |name| row.text.include?(name) }, row.text ] }
      expect(response).to have_http_status(:ok)
      expect(rows["Beta"]).to include("$0.0123")
      expect(rows["Alpha"]).not_to include("$")
      expect(rows["Gamma"]).not_to include("$")
    end

    it "queries ruby_llm_usages the same number of times however many runs are on the page", :aggregate_failures do
      create(:orchestration_pipeline_run, pipeline: create(:orchestration_pipeline), status: "completed")
      few = usage_queries { get orchestration_pipeline_runs_path }

      3.times { create(:orchestration_pipeline_run, pipeline: create(:orchestration_pipeline), status: "completed") }
      many = usage_queries { get orchestration_pipeline_runs_path }

      expect(few).not_to be_empty
      expect(many.size).to eq(few.size)
    end
  end
end

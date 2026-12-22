require "rails_helper"

RSpec.describe "Orchestration::PipelineRuns" do
  describe "GET /orchestration/pipelines/:pipeline_id/pipeline_runs" do
    it "returns 200 and lists runs with status, triggered_by, and timestamps" do
      pipeline = create(:orchestration_pipeline, name: "My Pipeline")
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed",
             triggered_by: "manual", started_at: Time.zone.parse("2026-03-01 10:00:00"),
             finished_at: Time.zone.parse("2026-03-01 10:05:00"))

      get orchestration_pipeline_pipeline_runs_path(pipeline)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Completed")
      expect(response.body).to include("manual")
    end

    it "shows empty state when no runs exist" do
      pipeline = create(:orchestration_pipeline)

      get orchestration_pipeline_pipeline_runs_path(pipeline)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No runs yet")
    end

    it "lists runs in reverse chronological order" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed",
             created_at: 2.hours.ago)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "failed",
             created_at: 1.hour.ago)

      get orchestration_pipeline_pipeline_runs_path(pipeline)

      expect(response).to have_http_status(:ok)
      expect(response.body.index("Failed")).to be < response.body.index("Completed")
    end
  end

  describe "GET /orchestration/pipelines/:pipeline_id/pipeline_runs/:id" do
    let(:pipeline) { create(:orchestration_pipeline, name: "My Pipeline") }
    let(:step) { create(:orchestration_step, pipeline: pipeline, name: "Parse Step", position: 1) }
    let(:action) { create(:orchestration_action, name: "Parser Action") }
    let(:step_action) { create(:orchestration_step_action, step: step, action: action, position: 1) }

    it "returns 200 and shows run details" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed",
                   triggered_by: "manual", started_at: Time.zone.parse("2026-03-01 10:00:00"),
                   finished_at: Time.zone.parse("2026-03-01 10:05:00"))

      get orchestration_pipeline_pipeline_run_path(pipeline, run)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Completed")
      expect(response.body).to include("manual")
    end

    it "shows step-level derived status for action_runs" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed")
      create(:orchestration_action_run, pipeline_run: run, step_action: step_action,
             status: "completed", started_at: Time.zone.parse("2026-03-01 10:00:00"),
             finished_at: Time.zone.parse("2026-03-01 10:01:00"))

      get orchestration_pipeline_pipeline_run_path(pipeline, run)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Parse Step")
      expect(response.body).to include("Parser Action")
    end

    it "shows formatted JSON for action_run input and output" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed")
      create(:orchestration_action_run, pipeline_run: run, step_action: step_action,
             status: "completed", input: { "email" => "test@example.com" },
             output: { "result" => "ok" })

      get orchestration_pipeline_pipeline_run_path(pipeline, run)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("test@example.com")
      expect(response.body).to include("result")
    end

    it "shows error text when action_run has an error" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "failed",
                   error: "Pipeline failed")
      create(:orchestration_action_run, pipeline_run: run, step_action: step_action,
             status: "failed", error: "Action timed out")

      get orchestration_pipeline_pipeline_run_path(pipeline, run)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Action timed out")
    end
  end

  describe "Resume button on GET .../pipeline_runs/:id (GH #185)" do
    let(:pipeline) { create(:orchestration_pipeline) }

    def show(run) = get(orchestration_pipeline_pipeline_run_path(pipeline, run))

    it "shows a Resume button posting to the resume route for a failed run" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed")

      show(run)

      expect(response.body).to include("Resume")
      expect(response.body).to include(resume_orchestration_pipeline_pipeline_run_path(pipeline, run))
    end

    it "shows it for a stale running run" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago)

      show(run)

      expect(response.body).to include(resume_orchestration_pipeline_pipeline_run_path(pipeline, run))
    end

    it "does not show it for an active run with a fresh heartbeat" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.hour.ago, heartbeat_at: 1.minute.ago)

      show(run)

      expect(response.body).not_to include("Resume")
      expect(response.body).not_to include(resume_orchestration_pipeline_pipeline_run_path(pipeline, run))
    end

    it "does not show it for a completed run" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed")

      show(run)

      expect(response.body).not_to include("Resume")
    end
  end

  describe "POST /orchestration/pipelines/:pipeline_id/pipeline_runs/:id/resume (GH #185)" do
    let(:pipeline) { create(:orchestration_pipeline) }
    let(:run_path) { orchestration_pipeline_pipeline_run_path(pipeline, run) }

    def resume = post(resume_orchestration_pipeline_pipeline_run_path(pipeline, run))

    context "with a failed run" do
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "failed", error: "boom") }

      it "resets the run, enqueues PipelineRunJob with its id and redirects to the run with a notice", :aggregate_failures do
        expect { resume }.to have_enqueued_job(PipelineRunJob).with(run.id).exactly(:once)

        expect(response).to redirect_to(run_path)
        expect(flash[:notice]).to be_present
        expect(run.reload).to have_attributes(status: "pending", error: nil)
      end
    end

    context "with a stale running run" do
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago) }

      it "accepts it" do
        expect { resume }.to have_enqueued_job(PipelineRunJob).with(run.id)

        expect(response).to redirect_to(run_path)
        expect(flash[:notice]).to be_present
      end
    end

    context "with an active run with a fresh heartbeat" do
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.hour.ago, heartbeat_at: 1.minute.ago) }

      it "refuses: nothing enqueued, alert shown, run untouched", :aggregate_failures do
        expect { resume }.not_to have_enqueued_job(PipelineRunJob)

        expect(response).to redirect_to(run_path)
        expect(flash[:alert]).to be_present
        expect(flash[:notice]).to be_blank
        expect(run.reload.status).to eq("running")
      end
    end

    context "with a completed run" do
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "completed") }

      it "refuses with an alert and enqueues nothing", :aggregate_failures do
        expect { resume }.not_to have_enqueued_job(PipelineRunJob)

        expect(response).to redirect_to(run_path)
        expect(flash[:alert]).to be_present
        expect(run.reload.status).to eq("completed")
      end
    end

    context "when another run of the pipeline is already active" do
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "failed") }

      before { create(:orchestration_pipeline_run, pipeline:, status: "running", heartbeat_at: 1.minute.ago) }

      it "refuses with an alert and enqueues nothing" do
        expect { resume }.not_to have_enqueued_job(PipelineRunJob)

        expect(flash[:alert]).to be_present
        expect(run.reload.status).to eq("failed")
      end
    end

    context "with a run that belongs to another pipeline" do
      let(:run) { create(:orchestration_pipeline_run, status: "failed") }

      it "responds 404 and enqueues nothing" do
        expect { resume }.not_to have_enqueued_job(PipelineRunJob)

        expect(response).to have_http_status(:not_found)
        expect(run.reload.status).to eq("failed")
      end
    end
  end

  # GH #179: run scope and deleting unfinished runs.
  describe "single-step runs in the history" do
    let(:pipeline) { create(:orchestration_pipeline) }
    let(:step) { create(:orchestration_step, pipeline:, position: 1, name: "Classify") }

    it "shows the scope of each run" do
      create(:orchestration_pipeline_run, pipeline:, status: "completed")
      create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step)

      get orchestration_pipeline_pipeline_runs_path(pipeline)

      expect(response.body).to include("Scope", "Full", "Classify")
    end

    it "offers Delete only for deletable runs", :aggregate_failures do
      failed = create(:orchestration_pipeline_run, pipeline:, status: "failed")
      done = create(:orchestration_pipeline_run, pipeline:, status: "completed")

      get orchestration_pipeline_pipeline_runs_path(pipeline)

      page = Nokogiri::HTML(response.body)
      expect(page.css("form[action='#{orchestration_pipeline_pipeline_run_path(pipeline, failed)}']")).to be_present
      expect(page.css("form[action='#{orchestration_pipeline_pipeline_run_path(pipeline, done)}']")).to be_empty
    end

    it "shows the target step and the source run on the run page", :aggregate_failures do
      source = create(:orchestration_pipeline_run, pipeline:, status: "completed")
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step, source_run: source)

      get orchestration_pipeline_pipeline_run_path(pipeline, run)

      expect(response.body).to include("Classify")
      expect(response.body).to include(orchestration_pipeline_pipeline_run_path(pipeline, source))
    end
  end

  describe "DELETE /orchestration/pipelines/:pipeline_id/pipeline_runs/:id" do
    let(:pipeline) { create(:orchestration_pipeline) }

    it "deletes a failed run", :aggregate_failures do
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed")

      expect { delete orchestration_pipeline_pipeline_run_path(pipeline, run) }
        .to change(Orchestration::PipelineRun, :count).by(-1)

      expect(response).to have_http_status(:redirect)
      expect(flash[:notice]).to be_present
    end

    # Simulates a concurrent resume landing right after the controller loaded the run.
    def flip_status_after_first_find(status)
      flipped = false
      flip = lambda do |record|
        next if flipped

        flipped = true
        Orchestration::PipelineRun.where(id: record.id).update_all(status:)
      end
      Orchestration::PipelineRun.after_find(&flip)
      flip
    end

    it "keeps a run that stopped being deletable before the lock was taken", :aggregate_failures do
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed")
      flip = flip_status_after_first_find("running")

      expect { delete orchestration_pipeline_pipeline_run_path(pipeline, run) }
        .not_to change(Orchestration::PipelineRun, :count)

      expect(flash[:alert]).to be_present
      expect(run.reload.status).to eq("running")
    ensure
      Orchestration::PipelineRun.skip_callback(:find, :after, &flip)
    end

    it "deletes a completed single-step run along with its action runs" do
      step = create(:orchestration_step, pipeline:, position: 1)
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step)
      create(:orchestration_action_run, pipeline_run: run, status: "completed")

      expect { delete orchestration_pipeline_pipeline_run_path(pipeline, run) }
        .to change(Orchestration::ActionRun, :count).by(-1)
    end

    it "refuses a completed full run", :aggregate_failures do
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed")

      expect { delete orchestration_pipeline_pipeline_run_path(pipeline, run) }
        .not_to change(Orchestration::PipelineRun, :count)

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to be_present
    end

    it "refuses a run in progress", :aggregate_failures do
      run = create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.minute.ago, heartbeat_at: 1.minute.ago)

      expect { delete orchestration_pipeline_pipeline_run_path(pipeline, run) }
        .not_to change(Orchestration::PipelineRun, :count)

      expect(flash[:alert]).to be_present
    end

    it "is not found for a run of another pipeline" do
      run = create(:orchestration_pipeline_run, status: "failed")

      delete orchestration_pipeline_pipeline_run_path(pipeline, run)

      expect(response).to have_http_status(:not_found)
    end
  end

  # GH #269: cost per run and per step, from ruby_llm_usages rows carrying the run's workflow id
  describe "cost (GH #269)" do
    let(:pipeline) { create(:orchestration_pipeline, name: "Costly") }
    let(:page) { Nokogiri::HTML(response.body) }

    def add_usage(run, step: nil, cost: 0.0123, **attrs)
      RubyLLM::ActiveRecord::Usage.create!(
        { operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded", input_tokens: 100, output_tokens: 50,
          total_cost: cost, workflow_id: "pipeline-run-#{run.id}", workflow_step_id: step && "step-#{step.id}" }.merge(attrs)
      )
    end

    def usage_queries
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("ruby_llm_usages") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      statements
    end

    describe "GET .../pipeline_runs/:id" do
      let(:steps) { Array.new(3) { |i| create(:orchestration_step, pipeline:, name: "Step #{i + 1}", position: i + 1) } }
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "completed") }

      before do
        steps.each do |step|
          create(:orchestration_action_run, pipeline_run: run, step_action: create(:orchestration_step_action, step:, position: 1),
                                            status: "completed")
        end
        2.times { add_usage(run, step: steps[0]) } # two parallel actions of one step
        add_usage(run, step: steps[1], cost: 0.5)
        add_usage(create(:orchestration_pipeline_run, pipeline:, status: "completed"), step: steps[0], cost: 7) # another run
      end

      it "shows the total cost of the run", :aggregate_failures do
        get orchestration_pipeline_pipeline_run_path(pipeline, run)

        expect(response).to have_http_status(:ok)
        expect(page.css("[data-testid='run-cost']").text).to include("$0.5246")
      end

      it "shows each step's own cost, and a placeholder for a step without usage", :aggregate_failures do
        get orchestration_pipeline_pipeline_run_path(pipeline, run)

        costs = page.css("[data-testid='step-run']").map { |node| node.css("[data-testid='step-cost']").text.strip }
        expect(costs).to eq([ "$0.0246", "$0.5000", "—" ])
      end
    end

    describe "GET .../pipeline_runs/:id for a run without usage" do
      it "renders with a placeholder cost", :aggregate_failures do
        run = create(:orchestration_pipeline_run, pipeline:, status: "pending")

        get orchestration_pipeline_pipeline_run_path(pipeline, run)

        expect(response).to have_http_status(:ok)
        expect(page.css("[data-testid='run-cost']").text.strip).to eq("—")
      end
    end

    describe "GET .../pipeline_runs" do
      it "shows a cost per run in the history", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        days = { cheap: "2026-03-01", dear: "2026-03-02", free: "2026-03-03" }
        runs = days.transform_values do |day|
          create(:orchestration_pipeline_run, pipeline:, status: "completed", started_at: Time.zone.parse("#{day} 10:00:00"))
        end
        add_usage(runs[:cheap])
        2.times { add_usage(runs[:dear], cost: 0.5) }

        get orchestration_pipeline_pipeline_runs_path(pipeline)

        rows = days.transform_values { |day| page.css("tbody tr").find { |row| row.text.include?(day) }&.text }
        expect(response).to have_http_status(:ok)
        expect(rows[:cheap]).to include("$0.0123")
        expect(rows[:dear]).to include("$1.0000")
        expect(rows[:free]).not_to include("$")
      end

      it "queries ruby_llm_usages the same number of times however many runs are on the page", :aggregate_failures do
        add_usage(create(:orchestration_pipeline_run, pipeline:, status: "completed"))
        few = usage_queries { get orchestration_pipeline_pipeline_runs_path(pipeline) }

        3.times { add_usage(create(:orchestration_pipeline_run, pipeline:, status: "completed")) }
        many = usage_queries { get orchestration_pipeline_pipeline_runs_path(pipeline) }

        expect(few).not_to be_empty
        expect(many.size).to eq(few.size)
      end
    end
  end
end

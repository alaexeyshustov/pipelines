# Layer A system spec: proves the full UI → controller → job → runner wiring.
# Mistral is stubbed at the WebMock level with a canned JSON response —
# VCR is NOT used here, removing the "VCR cassette state inside a fiber" risk.
#
# The factory pipeline has initial_input_schema set, which triggers the dialog
# branch of show.html.erb. The non-dialog "Run now" branch is out of scope.
#
# KNOWN GAP: Multi-fiber fan-out is not exercised. Single-step, single-action pipeline.

require "rails_helper"

RSpec.describe "Pipeline run flow", :js do
  let(:pipeline) do
    create(:orchestration_pipeline,
           name: "Test Classification Pipeline",
           initial_input_schema: {
             "type" => "object",
             "required" => [],
             "properties" => {
               "email_body" => { "type" => "string" }
             }
           })
  end

  let(:step) { create(:orchestration_step, pipeline: pipeline, name: "classify", position: 1) }

  let(:classify_agent_record) do
    create(:orchestration_agent, name: "Emails::ClassifyAgent", model: "mistral-large-latest")
  end

  let(:classify_action) do
    create(:orchestration_action, agent: classify_agent_record)
  end

  before do
    create(:orchestration_step_action,
           step: step,
           action: classify_action,
           position: 1)
    # No input_mapping needed — the WebMock stub fires regardless of request body.
  end

  # Mistral at the WebMock level, answering in the ClassifyAgent schema
  # (wire format from spec/cassettes/orchestration/pipeline_lifecycle/classify_agent_run.yml).
  def stub_mistral_classification
    stub_request(:post, %r{api\.mistral\.ai/v1/chat/completions}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: {
        id: "cmpl-test", object: "chat.completion", model: "mistral-large-latest",
        choices: [ {
          index: 0, finish_reason: "stop",
          message: { role: "assistant", content: '{"results":[{"id":"email-1","tags":["job","application"]}]}', tool_calls: nil }
        } ],
        usage: { prompt_tokens: 50, completion_tokens: 20, total_tokens: 70 }
      }.to_json
    )
  end

  # Opens the native <dialog> via Stimulus (stimulus-components/dialog calls showModal()) and submits it.
  def run_from_dialog
    visit orchestration_pipeline_path(pipeline)
    click_button "Run now"
    within("dialog[open]", wait: 2) do
      # Value is irrelevant — the WebMock stub matches by URL only
      fill_in "Email body", with: "Congratulations on your application"
      click_button "Run"
    end
  end

  it "runs a pipeline through the dialog UI and completes it" do
    mistral_stub = stub_mistral_classification
    run_from_dialog

    expect(page).to have_content("Pipeline run triggered", wait: 5)
    expect(mistral_stub).to have_been_requested.times(1)
    expect(Orchestration::PipelineRun.last.status).to eq("completed")
  end

  it "shows the completed run in the run history" do
    stub_mistral_classification
    run_from_dialog
    expect(page).to have_content("Pipeline run triggered", wait: 5)

    click_link "Run History"
    expect(page).to have_content("Completed", wait: 5)
  end

  # GH #185: resuming an interrupted run from the run page (system specs run jobs inline).
  describe "resuming a run" do
    let(:step_two) { create(:orchestration_step, pipeline: pipeline, name: "summarize", position: 2) }
    let(:second_step_action) do
      create(:orchestration_step_action, step: step_two, position: 1, output_key: "summary",
             action: create(:orchestration_action, agent: classify_agent_record))
    end
    let(:first_step_action) { Orchestration::StepAction.find_by!(step: step) }
    let(:completed_at) { Time.zone.local(2026, 3, 1, 10, 0, 5) }

    def open_run_page(run)
      visit orchestration_pipeline_pipeline_run_path(pipeline, run)
    end

    it "shows Resume for a failed run, and clicking it finishes only the unfinished step", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      second_step_action
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "failed", error: "boom",
                   started_at: 1.hour.ago, finished_at: 50.minutes.ago)
      done = create(:orchestration_action_run, pipeline_run: run, step_action: first_step_action, status: "completed",
                    output: { "results" => [] }, started_at: Time.zone.local(2026, 3, 1, 10), finished_at: completed_at)
      failed = create(:orchestration_action_run, pipeline_run: run, step_action: second_step_action, status: "failed",
                      error: "boom", finished_at: 50.minutes.ago)
      mistral_stub = stub_mistral_classification

      open_run_page(run)
      click_button "Resume"

      expect(page).to have_content("Completed", wait: 5)
      expect(run.reload).to have_attributes(status: "completed", error: nil)
      expect(mistral_stub).to have_been_requested.times(1)
      expect(done.reload).to have_attributes(status: "completed", finished_at: completed_at)
      expect(failed.reload.status).to eq("completed")
      expect(Orchestration::ActionRun.where(pipeline_run: run).count).to eq(2)
    end

    it "offers Resume for a stale running run" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "running",
                   started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago)

      open_run_page(run)

      expect(page).to have_button("Resume")
    end

    it "shows no Resume button for a run that is still running" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "running",
                   started_at: 1.hour.ago, heartbeat_at: 1.minute.ago)

      open_run_page(run)

      expect(page).to have_content("Running")
      expect(page).to have_no_button("Resume")
      expect(page).to have_no_link("Resume")
    end

    it "shows no Resume button for a completed run" do
      run = create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed")

      open_run_page(run)

      expect(page).to have_no_button("Resume")
    end
  end

  # GH #179: run one step from the pipeline page (system specs run jobs inline).
  describe "running a single step" do
    let(:step_two) { create(:orchestration_step, pipeline: pipeline, name: "summarize", position: 2) }
    let(:second_step_action) do
      create(:orchestration_step_action, step: step_two, position: 1, output_key: "summary",
             action: create(:orchestration_action, agent: classify_agent_record))
    end
    let(:first_step_action) { Orchestration::StepAction.find_by!(step: step) }

    before { second_step_action }

    it "runs step 2 once step 1 completed and lists it in the history as a single-step run", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_mistral_classification
      # Step 1 already completed in an earlier run (seeded, so only step 2 reaches the stubbed LLM).
      earlier = create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed")
      create(:orchestration_action_run, pipeline_run: earlier, step_action: first_step_action,
                                        status: "completed", output: { "results" => [] })

      visit orchestration_pipeline_path(pipeline)
      within(:xpath, "//*[contains(@class,'px-6')][.//p[normalize-space()='summarize']]", match: :first) do
        click_button "Run this step"
      end

      expect(page).to have_content("Pipeline run triggered", wait: 5)
      expect(Orchestration::PipelineRun.recent_first.first).to have_attributes(target_step: step_two, status: "completed")
      click_link "Run History"
      expect(page).to have_content("summarize", wait: 5)
    end

    it "disables Run this step for a step whose predecessor has not completed" do
      visit orchestration_pipeline_path(pipeline)

      expect(page).to have_button("Run this step", disabled: true, count: 1)
    end

    it "deletes an unfinished run from the history" do
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "failed", error: "boom")

      visit orchestration_pipeline_pipeline_runs_path(pipeline)
      accept_confirm { click_button "Delete" }

      expect(page).to have_content("No runs yet", wait: 5)
      expect(Orchestration::PipelineRun.count).to eq(0)
    end
  end
end

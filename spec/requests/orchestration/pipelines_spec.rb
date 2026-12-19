require "rails_helper"

RSpec.describe "Orchestration::Pipelines" do
  describe "GET /orchestration/pipelines" do
    it "returns 200 and lists pipelines with step count and enabled status" do
      pipeline = create(:orchestration_pipeline, name: "My Pipeline", enabled: true)
      create(:orchestration_step, pipeline: pipeline)
      create(:orchestration_step, pipeline: pipeline)

      get orchestration_pipelines_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("My Pipeline")
      expect(response.body).to include("2")
    end

    it "shows disabled status for disabled pipeline" do
      create(:orchestration_pipeline, name: "Disabled Pipeline", enabled: false)

      get orchestration_pipelines_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Disabled Pipeline")
    end
  end

  describe "GET /orchestration/pipelines/new" do
    it "returns 200 with form" do
      get new_orchestration_pipeline_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('name="orchestration_pipeline[name]"')
    end
  end

  describe "POST /orchestration/pipelines" do
    context "with valid params" do
      it "creates a pipeline and redirects" do
        expect {
          post orchestration_pipelines_path, params: {
            orchestration_pipeline: { name: "New Pipeline", description: "A desc", enabled: true }
          }
        }.to change(Orchestration::Pipeline, :count).by(1)

        expect(response).to redirect_to(orchestration_pipeline_path(Orchestration::Pipeline.last))
      end
    end

    context "with invalid params" do
      it "renders new with 422" do
        post orchestration_pipelines_path, params: {
          orchestration_pipeline: { name: "" }
        }

        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe "GET /orchestration/pipelines/:id" do
    it "returns 200 and shows pipeline name" do
      pipeline = create(:orchestration_pipeline, name: "Show Pipeline")

      get orchestration_pipeline_path(pipeline)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Show Pipeline")
    end

    it "shows ordered steps and their actions" do
      pipeline = create(:orchestration_pipeline, name: "Show Pipeline")
      step1 = create(:orchestration_step, pipeline: pipeline, name: "First Step", position: 1)
      create(:orchestration_step, pipeline: pipeline, name: "Second Step", position: 2)
      action = create(:orchestration_action, name: "My Action")
      create(:orchestration_step_action, step: step1, action: action, position: 1)

      get orchestration_pipeline_path(pipeline)

      expect(response.body).to include("First Step")
      expect(response.body).to include("Second Step")
      expect(response.body).to include("My Action")
    end

    it "displays latest run status when a run exists" do
      pipeline = create(:orchestration_pipeline, name: "Show Pipeline")
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed")

      get orchestration_pipeline_path(pipeline)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Completed")
    end

    it "shows the scope of the latest run", :aggregate_failures do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline:, name: "Scoped Step")
      create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step)

      get orchestration_pipeline_path(pipeline)

      expect(response.body).to include("Scope")
      expect(response.body).to include("Scoped Step")
    end
  end

  describe "GET /orchestration/pipelines/:id/edit" do
    it "returns 200 with form populated" do
      pipeline = create(:orchestration_pipeline, name: "Edit Me")

      get edit_orchestration_pipeline_path(pipeline)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Edit Me")
    end
  end

  describe "PATCH /orchestration/pipelines/:id" do
    context "with valid params" do
      it "updates and redirects" do
        pipeline = create(:orchestration_pipeline, name: "Old Name")

        patch orchestration_pipeline_path(pipeline), params: {
          orchestration_pipeline: { name: "New Name", description: "New description" }
        }

        expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
        expect(pipeline.reload).to have_attributes(name: "New Name", description: "New description")
      end

      it "updates initial_input_schema and redirects" do
        pipeline = create(:orchestration_pipeline)
        schema = { "type" => "object", "properties" => { "email" => { "type" => "string" } } }

        patch orchestration_pipeline_path(pipeline), params: {
          orchestration_pipeline: { name: pipeline.name, initial_input_schema: schema.to_json }
        }

        expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
        expect(pipeline.reload.initial_input_schema).to eq(schema)
      end

      it "clears initial_input_schema when empty JSON object submitted" do
        schema = { "type" => "object", "properties" => {} }
        pipeline = create(:orchestration_pipeline, initial_input_schema: schema)

        patch orchestration_pipeline_path(pipeline), params: {
          orchestration_pipeline: { name: pipeline.name, initial_input_schema: "{}" }
        }

        expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
        expect(pipeline.reload.initial_input_schema).to eq({})
      end
    end

    context "with invalid params" do
      it "renders edit with 422" do
        pipeline = create(:orchestration_pipeline)

        patch orchestration_pipeline_path(pipeline), params: {
          orchestration_pipeline: { name: "" }
        }

        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe "DELETE /orchestration/pipelines/:id" do
    it "destroys pipeline and cascades through steps and step_actions" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline, position: 1)
      action = create(:orchestration_action)
      create(:orchestration_step_action, step: step, action: action, position: 1)

      expect {
        delete orchestration_pipeline_path(pipeline)
      }.to change(Orchestration::Pipeline, :count).by(-1)
        .and change(Orchestration::Step, :count).by(-1)
        .and change(Orchestration::StepAction, :count).by(-1)

      expect(response).to redirect_to(orchestration_pipelines_path)
    end
  end

  describe "POST /orchestration/pipelines/:pipeline_id/steps" do
    it "adds a step to the pipeline and redirects to show" do
      pipeline = create(:orchestration_pipeline)

      expect {
        post orchestration_pipeline_steps_path(pipeline), params: {
          orchestration_step: { name: "New Step" }
        }
      }.to change(Orchestration::Step, :count).by(1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(Orchestration::Step.last.position).to eq(1)
    end

    it "appends step after existing steps" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_step, pipeline: pipeline, position: 1)

      post orchestration_pipeline_steps_path(pipeline), params: {
        orchestration_step: { name: "Second Step" }
      }

      expect(Orchestration::Step.last.position).to eq(2)
    end

    it "renders pipeline show with 422 on invalid params" do
      pipeline = create(:orchestration_pipeline)

      post orchestration_pipeline_steps_path(pipeline), params: {
        orchestration_step: { name: "" }
      }

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "PATCH /orchestration/pipelines/:pipeline_id/steps/:id" do
    it "updates step name and redirects to show" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline, name: "Old", position: 1)

      patch orchestration_pipeline_step_path(pipeline, step), params: {
        orchestration_step: { name: "Updated" }
      }

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(step.reload.name).to eq("Updated")
    end

    it "renders show with 422 on invalid params" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline, position: 1)

      patch orchestration_pipeline_step_path(pipeline, step), params: {
        orchestration_step: { name: "" }
      }

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "DELETE /orchestration/pipelines/:pipeline_id/steps/:id" do
    it "removes step from pipeline and redirects to show" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline, position: 1)

      expect {
        delete orchestration_pipeline_step_path(pipeline, step)
      }.to change(Orchestration::Step, :count).by(-1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
    end
  end

  describe "PATCH /orchestration/pipelines/:pipeline_id/steps/:id/move_up" do
    it "swaps position with the step above and redirects" do
      pipeline = create(:orchestration_pipeline)
      step1 = create(:orchestration_step, pipeline: pipeline, position: 1)
      step2 = create(:orchestration_step, pipeline: pipeline, position: 2)

      patch move_up_orchestration_pipeline_step_path(pipeline, step2)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(step2.reload.position).to eq(1)
      expect(step1.reload.position).to eq(2)
    end

    it "does nothing when step is already first and redirects" do
      pipeline = create(:orchestration_pipeline)
      step1 = create(:orchestration_step, pipeline: pipeline, position: 1)

      patch move_up_orchestration_pipeline_step_path(pipeline, step1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(step1.reload.position).to eq(1)
    end
  end

  describe "PATCH /orchestration/pipelines/:pipeline_id/steps/:id/move_down" do
    it "swaps position with the step below and redirects" do
      pipeline = create(:orchestration_pipeline)
      step1 = create(:orchestration_step, pipeline: pipeline, position: 1)
      step2 = create(:orchestration_step, pipeline: pipeline, position: 2)

      patch move_down_orchestration_pipeline_step_path(pipeline, step1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(step1.reload.position).to eq(2)
      expect(step2.reload.position).to eq(1)
    end

    it "does nothing when step is already last and redirects" do
      pipeline = create(:orchestration_pipeline)
      step1 = create(:orchestration_step, pipeline: pipeline, position: 1)

      patch move_down_orchestration_pipeline_step_path(pipeline, step1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(step1.reload.position).to eq(1)
    end
  end

  describe "POST /orchestration/pipelines/:pipeline_id/steps/:step_id/step_actions" do
    it "attaches an action to the step and redirects to pipeline show" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline, position: 1)
      action = create(:orchestration_action)

      expect {
        post orchestration_pipeline_step_step_actions_path(pipeline, step), params: {
          orchestration_step_action: { action_id: action.id }
        }
      }.to change(Orchestration::StepAction, :count).by(1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(Orchestration::StepAction.last.position).to eq(1)
    end
  end

  describe "POST /orchestration/pipelines/:id/run" do
    context "when the pipeline has an initial_input_schema" do
      let(:schema) do
        { "type" => "object", "required" => [ "date", "providers" ],
          "properties" => {
            "date"      => { "type" => "string" },
            "providers" => { "type" => "array" }
          } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }

      it "stores initial_input on the created PipelineRun" do
        allow(PipelineRunJob).to receive(:perform_later)
        post run_orchestration_pipeline_path(pipeline), params: {
          initial_input: { "date" => "2026-04-03", "providers" => [ "gmail" ] }
        }
        expect(Orchestration::PipelineRun.last.initial_input).to eq({ "date" => "2026-04-03", "providers" => [ "gmail" ] })
      end

      it "redirects with alert when initial_input is missing required fields" do
        post run_orchestration_pipeline_path(pipeline), params: {
          initial_input: { "date" => "2026-04-03" }
        }
        expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
        expect(flash[:alert]).to include("missing required key")
      end
    end

    context "when the schema has typed fields" do
      let(:schema) do
        { "type" => "object", "required" => [ "limit", "dry" ],
          "properties" => {
            "limit" => { "type" => "integer" },
            "dry"   => { "type" => "boolean" },
            "since" => { "type" => "string", "format" => "date" }
          } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }

      it "stores the posted \"5\" and \"1\" as 5 and true" do
        post run_orchestration_pipeline_path(pipeline), params: { initial_input: { "limit" => "5", "dry" => "1" } }

        expect(Orchestration::PipelineRun.last.initial_input).to eq("limit" => 5, "dry" => true)
        expect(flash[:alert]).to be_nil
      end

      it "drops a blank date" do
        post run_orchestration_pipeline_path(pipeline), params: { initial_input: { "limit" => "5", "dry" => "1", "since" => "" } }

        expect(Orchestration::PipelineRun.last.initial_input).not_to have_key("since")
      end

      it "stores an unchecked required boolean as false" do
        post run_orchestration_pipeline_path(pipeline), params: { initial_input: { "limit" => "5" } }

        expect(Orchestration::PipelineRun.last.initial_input).to eq("limit" => 5, "dry" => false)
      end

      it "refuses an unknown key" do
        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { "limit" => "5", "bogus" => "x" } }
        }.not_to change(Orchestration::PipelineRun, :count)

        expect(flash[:alert]).to include("bogus")
      end

      it "refuses a value that does not convert" do
        post run_orchestration_pipeline_path(pipeline), params: { initial_input: { "limit" => "many", "dry" => "1" } }

        expect(flash[:alert]).to include("limit")
      end

      it "enqueues the run" do
        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { "limit" => "5", "dry" => "1" } }
        }.to have_enqueued_job(PipelineRunJob)
      end
    end

    context "when initial_input is a scalar rather than a hash" do
      let(:pipeline) do
        create(:orchestration_pipeline, initial_input_schema: { "type" => "object", "required" => %w[limit],
                                                                "properties" => { "limit" => { "type" => "integer" } } })
      end

      it "refuses the run with the missing-field flash instead of failing" do
        expect { post run_orchestration_pipeline_path(pipeline), params: { initial_input: "foo" } }
          .not_to change(Orchestration::PipelineRun, :count)

        expect(response).to have_http_status(:redirect)
        expect(flash[:alert]).to be_present
      end
    end

    context "when the pipeline has no initial_input_schema" do
      it "creates a run ignoring any initial_input param" do
        pipeline = create(:orchestration_pipeline)
        allow(PipelineRunJob).to receive(:perform_later)
        post run_orchestration_pipeline_path(pipeline), params: {
          initial_input: { "anything" => "value" }
        }
        expect(Orchestration::PipelineRun.last.initial_input).to be_nil
      end
    end

    it "creates a PipelineRun with status pending and triggered_by manual" do
      pipeline = create(:orchestration_pipeline)
      allow(PipelineRunJob).to receive(:perform_later)

      expect {
        post run_orchestration_pipeline_path(pipeline)
      }.to change(Orchestration::PipelineRun, :count).by(1)

      run = Orchestration::PipelineRun.last
      expect(run.status).to eq("pending")
      expect(run.triggered_by).to eq("manual")
    end

    it "associates the created PipelineRun with the pipeline" do
      pipeline = create(:orchestration_pipeline)
      allow(PipelineRunJob).to receive(:perform_later)

      post run_orchestration_pipeline_path(pipeline)

      expect(Orchestration::PipelineRun.last.pipeline).to eq(pipeline)
    end

    it "enqueues PipelineRunJob with the pipeline_run_id" do
      pipeline = create(:orchestration_pipeline)
      expect { post run_orchestration_pipeline_path(pipeline) }
        .to(have_enqueued_job(PipelineRunJob).with { |id| expect(id).to eq(Orchestration::PipelineRun.last.id) })
    end

    it "redirects to pipeline show page with a notice" do
      pipeline = create(:orchestration_pipeline)
      allow(PipelineRunJob).to receive(:perform_later)

      post run_orchestration_pipeline_path(pipeline)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(flash[:notice]).to include("Pipeline run triggered.")
    end

    it "does not create a second run and redirects with alert when a pending run already exists" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending")

      expect {
        post run_orchestration_pipeline_path(pipeline)
      }.not_to change(Orchestration::PipelineRun, :count)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(flash[:alert]).to include("A run is already pending.")
    end

    it "does not create a run and redirects with alert when a run is already running" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "running")

      expect {
        post run_orchestration_pipeline_path(pipeline)
      }.not_to change(Orchestration::PipelineRun, :count)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
    end
  end

  describe "PATCH /orchestration/pipelines/:id/toggle" do
    it "disables an enabled pipeline and redirects" do
      pipeline = create(:orchestration_pipeline, enabled: true)

      patch toggle_orchestration_pipeline_path(pipeline)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(pipeline.reload.enabled).to be false
    end

    it "enables a disabled pipeline and redirects" do
      pipeline = create(:orchestration_pipeline, enabled: false)

      patch toggle_orchestration_pipeline_path(pipeline)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(pipeline.reload.enabled).to be true
    end
  end

  describe "PATCH /orchestration/pipelines/:id/toggle redirect target" do
    let(:pipeline) { create(:orchestration_pipeline, enabled: true) }

    it "falls back to the pipeline for an external Referer" do
      patch toggle_orchestration_pipeline_path(pipeline), headers: { "Referer" => "https://evil.example/phish" }

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
    end

    it "falls back to the pipeline for a protocol-relative Referer" do
      patch toggle_orchestration_pipeline_path(pipeline), headers: { "Referer" => "//evil.example" }

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
    end

    it "falls back to the pipeline without a Referer" do
      patch toggle_orchestration_pipeline_path(pipeline)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
    end

    it "redirects back to a same-host Referer" do
      patch toggle_orchestration_pipeline_path(pipeline), headers: { "Referer" => orchestration_pipelines_url }

      expect(response).to redirect_to(orchestration_pipelines_url)
    end
  end

  describe "POST /orchestration/pipelines with cron_expression" do
    it "creates a pipeline with cron_expression" do
      post orchestration_pipelines_path, params: {
        orchestration_pipeline: { name: "Cron Pipeline", cron_expression: "0 * * * *", enabled: true }
      }

      expect(response).to redirect_to(orchestration_pipeline_path(Orchestration::Pipeline.last))
      expect(Orchestration::Pipeline.last.cron_expression).to eq("0 * * * *")
    end
  end

  describe "DELETE /orchestration/pipelines/:pipeline_id/steps/:step_id/step_actions/:id" do
    it "detaches action from step and redirects to pipeline show" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline, position: 1)
      action = create(:orchestration_action)
      step_action = create(:orchestration_step_action, step: step, action: action, position: 1)

      expect {
        delete orchestration_pipeline_step_step_action_path(pipeline, step, step_action)
      }.to change(Orchestration::StepAction, :count).by(-1)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
    end
  end

  describe "the Email Ingestion run dialog" do
    include ActiveJob::TestHelper

    let(:pipeline) { Orchestration::PipelineImporter.call(JSON.parse(Rails.root.join("config/pipelines/email_ingestion.json").read)).pipelines.sole }

    describe "GET /orchestration/pipelines/:id" do
      it "shows when each provider was last synced, 'never' for one that was not" do
        create(:email_sync_cursor, provider: "gmail", last_synced_at: Time.utc(2026, 3, 20, 14, 3))

        get orchestration_pipeline_path(pipeline)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Last synced: gmail 2026-03-20 14:03, yahoo never")
      end

      it "describes the fields of the run form" do
        get orchestration_pipeline_path(pipeline)

        expect(response.body).to include("Mailboxes to read.")
        expect(response.body).to include("Leave empty to fetch mail received since the last sync.")
      end

      it "offers a date input per date field and a checkbox per provider" do
        get orchestration_pipeline_path(pipeline)

        page = Nokogiri::HTML(response.body)
        expect(page.css("input[type='date'][name='initial_input[date_from]']")).to be_present
        expect(page.css("input[type='date'][name='initial_input[date_to]']")).to be_present
        run_now_dialog = page.css("dialog").first # the first step's "Run this step" dialog repeats the same fields
        expect(run_now_dialog.css("input[type='checkbox'][name='initial_input[providers][]']").pluck("value")).to match_array(%w[gmail yahoo])
      end

      it "shows no hints on another pipeline's run dialog" do
        schema = { "type" => "object", "required" => [ "date" ], "properties" => { "date" => { "type" => "string" } } }
        other = create(:orchestration_pipeline, name: "Fetcher Pipeline", initial_input_schema: schema)
        step = create(:orchestration_step, pipeline: other, position: 1)
        create(:orchestration_step_action, step:, position: 1,
                                           action: create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher"))

        get orchestration_pipeline_path(other)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Last synced")
        expect(Nokogiri::HTML(response.body).css("input[name='initial_input[date]']")).to be_present
      end

      it "shows no hints for a pipeline without steps" do
        get orchestration_pipeline_path(create(:orchestration_pipeline, initial_input_schema: { "type" => "object", "properties" => {} }))

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Last synced")
      end
    end

    describe "POST /orchestration/pipelines/:id/run" do
      it "accepts blank dates, as the form sends them, and drops them", :aggregate_failures do
        params = { initial_input: { providers: [ "gmail" ], date_from: "", date_to: "" } }

        expect { post run_orchestration_pipeline_path(pipeline), params: }.to change(Orchestration::PipelineRun, :count).by(1)

        expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
        expect(flash[:notice]).to eq("Pipeline run triggered.")
        expect(Orchestration::PipelineRun.last.initial_input).to eq("providers" => [ "gmail" ])
      end

      it "enqueues the run for the blank-date request" do
        params = { initial_input: { providers: [ "gmail" ], date_from: "", date_to: "" } }

        expect { post run_orchestration_pipeline_path(pipeline), params: }.to have_enqueued_job(PipelineRunJob)
      end

      it "shows the form error when no provider was ticked", :aggregate_failures do
        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { date_from: "", date_to: "" } }
        }.not_to change(Orchestration::PipelineRun, :count)

        expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
        expect(flash[:alert]).to include("providers")
      end

      it "enqueues nothing when no provider was ticked" do
        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { date_from: "", date_to: "" } }
        }.not_to have_enqueued_job(PipelineRunJob)
      end

      it "refuses an invalid date and names the field", :aggregate_failures do
        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { providers: [ "gmail" ], date_from: "not-a-date", date_to: "" } }
        }.not_to change(Orchestration::PipelineRun, :count)

        expect(flash[:alert]).to include("date_from")
      end

      it "fails a run whose date_to is in the future" do
        perform_enqueued_jobs(only: PipelineRunJob) do
          post run_orchestration_pipeline_path(pipeline),
               params: { initial_input: { providers: [ "gmail" ], date_from: "2026-01-01", date_to: 2.days.from_now.to_date.iso8601 } }
        end

        expect(Orchestration::PipelineRun.last).to have_attributes(status: "failed", error: a_string_including("date_to"))
      end

      it "rejects a second run while one is active" do
        create(:orchestration_pipeline_run, pipeline:, status: "running", heartbeat_at: 1.minute.ago)

        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { providers: [ "gmail" ] } }
        }.not_to change(Orchestration::PipelineRun, :count)
        expect(flash[:alert]).to include("already pending")
      end

      it "accepts a run when the active one has gone stale" do
        allow(PipelineRunJob).to receive(:perform_later)
        create(:orchestration_pipeline_run, pipeline:, status: "running", heartbeat_at: 30.minutes.ago)

        expect {
          post run_orchestration_pipeline_path(pipeline), params: { initial_input: { providers: [ "gmail" ] } }
        }.to change(Orchestration::PipelineRun, :count).by(1)
      end
    end
  end

  # GH #179: POST run with a step_id runs one step.
  describe "POST /orchestration/pipelines/:id/run with step_id" do
    let(:pipeline) { create(:orchestration_pipeline) }
    let!(:first_step) { create(:orchestration_step, pipeline:, position: 1, name: "Fetch") }
    let!(:second_step) { create(:orchestration_step, pipeline:, position: 2, name: "Classify") }
    let!(:first_action) { create(:orchestration_step_action, step: first_step, position: 1, output_key: "fetched") }

    before { allow(PipelineRunJob).to receive(:perform_later) }

    it "creates a single-step run of the first step" do
      expect { post run_orchestration_pipeline_path(pipeline), params: { step_id: first_step.id } }
        .to change(Orchestration::PipelineRun.single_step, :count).by(1)

      expect(Orchestration::PipelineRun.last).to have_attributes(target_step: first_step, triggered_by: "manual")
      expect(flash[:notice]).to eq("Pipeline run triggered.")
    end

    it "enqueues the run" do
      post run_orchestration_pipeline_path(pipeline), params: { step_id: first_step.id }

      expect(PipelineRunJob).to have_received(:perform_later).with(Orchestration::PipelineRun.last.id) # rubocop:disable RSpecRails/ReceivePerformLater
    end

    it "runs a later step once the previous one completed" do
      done = create(:orchestration_pipeline_run, pipeline:, status: "completed")
      create(:orchestration_action_run, pipeline_run: done, step_action: first_action, status: "completed", output: { "n" => 1 })

      post run_orchestration_pipeline_path(pipeline), params: { step_id: second_step.id }

      expect(Orchestration::PipelineRun.recent_first.first).to have_attributes(target_step: second_step, source_run: done)
    end

    it "redirects with the refusal when the previous step has not completed", :aggregate_failures do
      expect { post run_orchestration_pipeline_path(pipeline), params: { step_id: second_step.id } }
        .not_to change(Orchestration::PipelineRun, :count)

      expect(response).to redirect_to(orchestration_pipeline_path(pipeline))
      expect(flash[:alert]).to eq("Run step Fetch first.")
    end

    it "is not found for a step of another pipeline" do
      foreign = create(:orchestration_step)

      expect { post run_orchestration_pipeline_path(pipeline), params: { step_id: foreign.id } }
        .not_to change(Orchestration::PipelineRun, :count)

      expect(response).to have_http_status(:not_found)
    end

    it "passes the dialog's initial input on for the first step" do
      pipeline.update!(initial_input_schema: { "type" => "object", "required" => [ "date" ],
                                               "properties" => { "date" => { "type" => "string" } } })

      post run_orchestration_pipeline_path(pipeline), params: { step_id: first_step.id, initial_input: { "date" => "2026-04-03" } }

      expect(Orchestration::PipelineRun.last.initial_input).to eq({ "date" => "2026-04-03" })
    end
  end
end

require "rails_helper"

RSpec.describe Orchestration::PipelineRunForm do
  let(:pipeline) { create(:orchestration_pipeline) }
  let(:form) { described_class.new(pipeline: pipeline) }

  describe "#save" do
    context "when no active run exists" do
      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "creates a pipeline run with status pending and triggered_by manual" do
        expect { form.save }.to change(Orchestration::PipelineRun, :count).by(1)
        run = Orchestration::PipelineRun.last
        expect(run.status).to eq("pending")
        expect(run.triggered_by).to eq("manual")
      end

      it "returns true" do
        expect(form.save).to be true
      end

      it "exposes the created pipeline run" do
        form.save
        expect(form.pipeline_run).to be_a(Orchestration::PipelineRun)
        expect(form.pipeline_run).to be_persisted
      end
    end

    context "when a pending run already exists" do
      before { create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending") }

      it "does not create a new run" do
        expect { form.save }.not_to change(Orchestration::PipelineRun, :count)
      end

      it "returns false" do
        expect(form.save).to be false
      end

      it "adds an error message" do
        form.save
        expect(form.errors.full_messages).to include("A run is already pending.")
      end
    end

    context "when the active run's job died (heartbeat)" do
      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "is blocked by a running run with a recent heartbeat" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 1.hour.ago, heartbeat_at: 2.minutes.ago)

        expect(form.save).to be false
        expect(form.errors.full_messages).to include("A run is already pending.")
      end

      it "is not blocked by a running run whose heartbeat is older than 10 minutes" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 1.minute.ago, heartbeat_at: 11.minutes.ago)

        expect { expect(form.save).to be true }.to change(Orchestration::PipelineRun, :count).by(1)
      end

      it "falls back to started_at when there is no heartbeat: recent blocks, stale does not" do
        recent = create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 5.minutes.ago)
        expect(form.save).to be false

        recent.update!(started_at: 11.minutes.ago)
        expect(described_class.new(pipeline: pipeline).save).to be true
      end

      it "falls back to created_at when there is neither: a stale pending run does not block" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending", created_at: 11.minutes.ago)

        expect(form.save).to be true
      end
    end

    context "when a running run already exists" do
      before { create(:orchestration_pipeline_run, pipeline: pipeline, status: "running") }

      it "does not create a new run and is invalid" do
        form.save
        expect(form.errors).not_to be_empty
      end
    end

    context "when pipeline has a schema and initial_input is valid" do
      let(:schema) do
        { "type" => "object", "required" => [ "date" ],
          "properties" => { "date" => { "type" => "string" } } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }
      let(:raw_params) { { "date" => "2026-05-20" } }
      let(:form) { described_class.new(pipeline: pipeline, initial_input: raw_params) }

      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "creates the run with initial_input set" do
        form.save
        expect(Orchestration::PipelineRun.last.initial_input).to eq("date" => "2026-05-20")
      end
    end

    context "when pipeline has a schema and initial_input is missing a required field" do
      let(:schema) do
        { "type" => "object", "required" => [ "date" ],
          "properties" => { "date" => { "type" => "string" } } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }
      let(:raw_params) { {} }
      let(:form) { described_class.new(pipeline: pipeline, initial_input: raw_params) }

      it "returns false" do
        expect(form.save).to be false
      end

      it "adds a schema validation error" do
        form.save
        expect(form.errors.full_messages.first).to include("missing required key")
      end
    end

    context "when pipeline has a hardcoded array field with items enum" do
      let(:schema) do
        { "type" => "object", "required" => [ "cols" ],
          "properties" => {
            "cols" => { "type" => "array", "format" => "hardcoded",
                        "items" => { "type" => "string", "enum" => [ "company", "job_title" ] } }
          } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }
      let(:form) { described_class.new(pipeline: pipeline) }

      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "injects all items enum values as the hardcoded array" do
        form.save
        expect(Orchestration::PipelineRun.last.initial_input).to include("cols" => [ "company", "job_title" ])
      end

      it "saves successfully" do
        expect(form.save).to be true
      end
    end

    context "when pipeline has a hardcoded array field without items enum" do
      let(:schema) do
        { "type" => "object", "required" => [ "tags" ],
          "properties" => {
            "tags" => { "type" => "array", "format" => "hardcoded", "items" => {} }
          } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }
      let(:form) { described_class.new(pipeline: pipeline) }

      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "injects an empty array and saves successfully" do
        expect(form.save).to be true
        expect(Orchestration::PipelineRun.last.initial_input).to include("tags" => [])
      end
    end

    context "when pipeline has a hardcoded field that is required" do
      let(:schema) do
        { "type" => "object", "required" => [ "date", "topic" ],
          "properties" => {
            "date"  => { "type" => "string" },
            "topic" => { "type" => "string", "enum" => [ "job applications" ], "format" => "hardcoded" }
          } }
      end
      let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }
      let(:raw_params) { { "date" => "2026-05-20" } }
      let(:form) { described_class.new(pipeline: pipeline, initial_input: raw_params) }

      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "saves successfully without the user supplying the hardcoded field" do
        expect(form.save).to be true
      end

      it "injects the hardcoded enum value into initial_input" do
        form.save
        expect(Orchestration::PipelineRun.last.initial_input).to include("topic" => "job applications")
      end
    end

    context "without initial_input_schema" do
      let(:form) do
        raw = { "anything" => "value" }
        described_class.new(pipeline: pipeline, initial_input: raw)
      end

      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "stores nil as initial_input regardless of params" do
        form.save
        expect(Orchestration::PipelineRun.last.initial_input).to be_nil
      end
    end
  end

  # GH #179: running one step.
  describe "with a target step" do
    subject(:form) { described_class.new(pipeline:, target_step:) }

    let!(:first_step) { create(:orchestration_step, pipeline:, position: 1, name: "Fetch") }
    let!(:second_step) { create(:orchestration_step, pipeline:, position: 2, name: "Classify") }
    let!(:first_action) { create(:orchestration_step_action, step: first_step, position: 1, output_key: "fetched") }
    let!(:second_action) do
      create(:orchestration_step_action, step: second_step, position: 1, output_key: "classified",
                                         input_mapping: { "items" => { "from" => "fetched" } })
    end
    let(:target_step) { second_step }
    let!(:previous_run) do
      create(:orchestration_pipeline_run, pipeline:, status: "completed", initial_input: { "q" => 1 }, created_at: 1.hour.ago)
    end

    def complete(run, step_action, output: { "n" => 1 })
      create(:orchestration_action_run, pipeline_run: run, step_action:, status: "completed", output:)
    end

    context "when the previous step completed in the latest run" do
      before { complete(previous_run, first_action) }

      it "creates a pending manual run that targets the step and continues the latest run", :aggregate_failures do
        expect { expect(form.save).to be(true) }.to change(Orchestration::PipelineRun, :count).by(1)

        expect(form.pipeline_run).to have_attributes(status: "pending", triggered_by: "manual", target_step: second_step,
                                                     source_run: previous_run)
      end

      it "copies the initial input of the oldest run of the source chain" do
        form.save

        expect(form.pipeline_run.initial_input).to eq({ "q" => 1 })
      end

      it "copies it from the chain root when the latest run is itself a single-step run" do
        latest = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: second_step, source_run: previous_run)
        complete(latest, second_action)

        form.save

        expect(Orchestration::PipelineRun.recent_first.first).to have_attributes(source_run: latest, initial_input: { "q" => 1 })
      end
    end

    context "when the previous step has not completed" do
      it "refuses and names the step to run first", :aggregate_failures do
        expect { expect(form.save).to be(false) }.not_to change(Orchestration::PipelineRun, :count)

        expect(form.errors.full_messages).to include("Run step Fetch first.")
      end
    end

    context "when the pipeline has no runs" do
      let!(:previous_run) { nil }

      it "refuses a later step" do
        expect(form.save).to be(false)
      end
    end

    context "when the step is disabled" do
      let!(:second_step) { create(:orchestration_step, pipeline:, position: 2, name: "Classify", enabled: false) }

      it "refuses" do
        expect(form.save).to be(false)
        expect(form.errors).not_to be_empty
      end
    end

    context "when a run is in progress" do
      before do
        complete(previous_run, first_action)
        create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.minute.ago, heartbeat_at: 1.minute.ago)
      end

      it "refuses like a full run does" do
        expect(form.save).to be(false)
        expect(form.errors.full_messages).to include("A run is already pending.")
      end
    end

    context "when a needed output is not available upstream" do
      let!(:second_action) do
        create(:orchestration_step_action, step: second_step, position: 1, output_key: "classified",
                                           input_mapping: { "items" => { "from" => "no_such_output" } })
      end

      before { complete(previous_run, first_action) }

      it "refuses with the step and the missing output", :aggregate_failures do
        expect(form.save).to be(false)

        expect(form.errors.full_messages.first).to match(/Classify needs output.*no_such_output/)
      end
    end

    context "when the step is the first one" do
      let(:target_step) { first_step }

      before { allow(PipelineRunJob).to receive(:perform_later) }

      it "starts without a source run, even after earlier runs", :aggregate_failures do
        expect(form.save).to be(true)

        expect(form.pipeline_run).to have_attributes(target_step: first_step, source_run: nil, initial_input: nil)
      end
    end

    context "when the first step is run from a pipeline with an initial input schema" do
      let(:target_step) { first_step }
      let(:pipeline) do
        create(:orchestration_pipeline,
               initial_input_schema: { "type" => "object", "required" => [ "date" ],
                                       "properties" => { "date" => { "type" => "string" } } })
      end

      it "stores the input of the dialog" do
        form = described_class.new(pipeline:, target_step: first_step,
                                   initial_input: { "date" => "2026-04-03" })

        expect(form.save).to be(true)
        expect(form.pipeline_run.initial_input).to eq({ "date" => "2026-04-03" })
      end

      it "refuses an input that misses a required field" do
        form = described_class.new(pipeline:, target_step: first_step, initial_input: {})

        expect(form.save).to be(false)
        expect(form.errors.full_messages.first).to include("missing required key")
      end
    end
  end

  describe "coercion of the initial input" do
    let(:schema) do
      { "type" => "object", "required" => [ "limit" ],
        "properties" => {
          "limit"  => { "type" => "integer" },
          "dry"    => { "type" => "boolean" },
          "tags"   => { "type" => "array", "items" => { "type" => "string" } },
          "source" => { "type" => "string", "format" => "hardcoded", "const" => "cli" }
        } }
    end
    let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }

    def form_for(input) = described_class.new(pipeline:, initial_input: input)

    it "converts the strings of a plain Hash to the schema types and adds the hardcoded values" do
      form = form_for("limit" => "5", "dry" => "1", "tags" => "a,b")

      expect(form.save).to be(true)
      expect(form.pipeline_run.initial_input).to eq("limit" => 5, "dry" => true, "tags" => %w[a b], "source" => "cli")
    end

    it "stores an absent boolean as false" do
      form = form_for("limit" => "5")

      form.save

      expect(form.pipeline_run.initial_input).to include("dry" => false)
    end

    it "puts a coercion error on base and creates no run" do
      form = form_for("limit" => "many")

      expect { expect(form.save).to be(false) }.not_to change(Orchestration::PipelineRun, :count)
      expect(form.errors[:base]).to include(a_string_including("limit"))
    end

    it "refuses an unknown key" do
      form = form_for("limit" => "5", "bogus" => "x")

      expect(form.save).to be(false)
      expect(form.errors[:base]).to include(a_string_including("bogus"))
    end

    it "still reports a missing required key from the schema validator" do
      form = form_for({})

      form.save

      expect(form.errors.full_messages.first).to include("missing required key")
    end

    it "accepts a nil input when nothing is required" do
      pipeline.update!(initial_input_schema: schema.merge("required" => []))
      form = form_for(nil)

      expect(form.save).to be(true)
    end
  end

  describe "a pipeline without an initial input schema" do
    it "gives the first step no source run and no input" do
      first = create(:orchestration_step, pipeline:, position: 1)
      create(:orchestration_pipeline_run, pipeline:, status: "completed")
      form = described_class.new(pipeline:, target_step: first)

      expect(form.save).to be(true)
      expect(form.pipeline_run).to have_attributes(source_run: nil, initial_input: nil)
    end
  end
end

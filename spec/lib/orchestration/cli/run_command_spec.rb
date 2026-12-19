require "rails_helper"

RSpec.describe Orchestration::Cli::RunCommand do
  let(:schema) do
    { "type" => "object",
      "required" => %w[providers date_from dry],
      "properties" => {
        "providers" => { "type" => "array", "items" => { "type" => "string", "enum" => %w[gmail yahoo] } },
        "date_from" => { "type" => "string", "format" => "date" },
        "dry"       => { "type" => "boolean" },
        "topic"     => { "type" => "string", "format" => "hardcoded", "const" => "jobs" }
      } }
  end
  let(:pipeline) { create(:orchestration_pipeline, name: "Ingest", initial_input_schema: schema) }
  let(:stdin) { "" }
  let(:interactive) { false }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:command) { described_class.new(input: StringIO.new(stdin), output: out, error: err, interactive:) }

  def run(pipeline: self.pipeline.id.to_s, step: nil, inputs: [], inline: false)
    command.call(pipeline:, step:, inputs:, inline:)
  end

  def last_run = Orchestration::PipelineRun.last

  describe "starting a run" do
    let(:inputs) { %w[providers=gmail,yahoo date_from=2026-12-01] }

    it "creates the run, enqueues the job, prints the run id to stdout and exits 0", :aggregate_failures do
      expect(run(inputs:)).to eq(0)

      expect(last_run).to have_attributes(triggered_by: "manual", status: "pending",
                                          initial_input: { "providers" => %w[gmail yahoo], "date_from" => "2026-12-01",
                                                           "dry" => false, "topic" => "jobs" })
      expect(PipelineRunJob).to have_been_enqueued.with(last_run.id)
      expect(out.string).to include("Run ##{last_run.id} enqueued (needs bin/jobs)")
      expect(err.string).to be_empty
    end

    it "finds the pipeline by name" do
      pipeline

      expect(run(pipeline: "Ingest", inputs:)).to eq(0)
    end

    it "accepts a value that contains an equals sign" do
      pipeline.update!(initial_input_schema: { "type" => "object", "properties" => { "q" => { "type" => "string" } } })

      expect(run(inputs: [ "q=a=b" ])).to eq(0)
      expect(last_run.initial_input).to eq("q" => "a=b")
    end
  end

  describe "inline runs" do
    let(:pipeline) { create(:orchestration_pipeline, name: "Ingest") }

    it "completes the run in this process and exits 0", :aggregate_failures do
      expect(run(inline: true)).to eq(0)

      expect(last_run.status).to eq("completed")
      expect(out.string).to include("completed")
      expect(PipelineRunJob).not_to have_been_enqueued
    end

    it "prints the error of a failed run and exits 1" do
      action = create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsFetcher")
      create(:orchestration_step_action, step: create(:orchestration_step, pipeline:, position: 1), action:)

      expect(run(inline: true)).to eq(1)

      expect(last_run.status).to eq("failed")
      expect(out.string).to include(last_run.error)
    end

    context "when another worker claims the run before this process does" do
      let(:claim_it) do
        proc do |record|
          record.update_columns(status: "running", started_at: Time.current, heartbeat_at: Time.current)
        end
      end

      before { Orchestration::PipelineRun.set_callback(:create, :after, claim_it) }

      after { Orchestration::PipelineRun.skip_callback(:create, :after, claim_it) }

      it "refuses with exit 4 instead of raising", :aggregate_failures do
        expect(run(inline: true)).to eq(4)
        expect(err.string).to start_with("ERROR:")
        expect(last_run.status).to eq("running")
      end
    end
  end

  describe "Ctrl-C during an inline run" do
    let(:pipeline) { create(:orchestration_pipeline, name: "Ingest") }
    let(:interrupting) do
      stub_const("InterruptingService", Class.new do
        include Orchestration::Executable

        input_schema({})

        def self.call(**) = raise(Interrupt)
      end)
    end

    before do
      stub_const("Orchestration::ServiceRegistry::REGISTRY", { "InterruptingService" => interrupting })
      action = create(:orchestration_action, :service_kind, agent_class: "InterruptingService")
      create(:orchestration_step_action, step: create(:orchestration_step, pipeline:, position: 1), action:)
    end

    it "propagates and leaves the run running instead of exiting 130" do
      expect { run(inline: true) }.to raise_error(Interrupt)

      expect(last_run.status).to eq("running")
    end
  end

  describe "a required array without minItems" do
    let(:schema) do
      { "type" => "object", "required" => %w[tags],
        "properties" => { "tags" => { "type" => "array", "items" => { "type" => "string" } } } }
    end

    it "takes a blank value as an empty list and starts the run", :aggregate_failures do
      expect(run(inputs: %w[tags=])).to eq(0)

      expect(last_run.initial_input).to eq("tags" => [])
    end

    it "exits 2 when the key is omitted", :aggregate_failures do
      expect(run).to eq(2)

      expect(err.string).to include("tags")
      expect(Orchestration::PipelineRun.count).to eq(0)
    end
  end

  describe "exit 2: usage" do
    it "needs --pipeline" do
      expect(run(pipeline: nil)).to eq(2)
      expect(err.string).to start_with("ERROR:")
      expect(Orchestration::PipelineRun.count).to eq(0)
    end

    it "refuses a pair without an equals sign" do
      expect(run(inputs: %w[providers])).to eq(2)
      expect(err.string).to include("providers")
    end

    it "refuses an unknown field" do
      expect(run(inputs: %w[bogus=1])).to eq(2)
      expect(err.string).to include("bogus")
    end

    it "refuses a hardcoded field" do
      expect(run(inputs: %w[topic=x])).to eq(2)
      expect(err.string).to include("topic")
    end

    it "names the field of an invalid value" do
      expect(run(inputs: %w[providers=gmail date_from=tomorrow])).to eq(2)
      expect(err.string).to include("date_from")
      expect(Orchestration::PipelineRun.count).to eq(0)
    end

    it "refuses inputs for a pipeline that takes none" do
      plain = create(:orchestration_pipeline)

      expect(run(pipeline: plain.id.to_s, inputs: %w[a=1])).to eq(2)
      expect(Orchestration::PipelineRun.count).to eq(0)
    end

    it "refuses inputs for a step that is not the first one" do
      create(:orchestration_step, pipeline:, position: 1)
      second = create(:orchestration_step, pipeline:, position: 2)

      expect(run(step: second.id.to_s, inputs: %w[providers=gmail])).to eq(2)
    end

    it "lists each missing required field with its accepted values when not interactive", :aggregate_failures do
      expect(run(inputs: %w[providers=gmail])).to eq(2)

      expect(err.string).to include("date_from", "YYYY-MM-DD")
      expect(err.string).not_to include("dry")
      expect(Orchestration::PipelineRun.count).to eq(0)
    end

    it "lists the accepted values of a missing enum" do
      expect(run).to eq(2)

      expect(err.string).to include("providers", "gmail", "yahoo")
    end
  end

  describe "exit 3: not found" do
    it "refuses an unknown pipeline" do
      expect(run(pipeline: "Nope")).to eq(3)
      expect(err.string).to include("Nope")
    end

    it "refuses an ambiguous pipeline name and lists the ids" do
      twins = create_list(:orchestration_pipeline, 2, name: "Twin")

      expect(run(pipeline: "Twin")).to eq(3)
      expect(err.string).to include(*twins.map { |twin| twin.id.to_s })
    end

    it "refuses an unknown step" do
      expect(run(step: "nope", inputs: %w[providers=gmail date_from=2026-12-01])).to eq(3)
    end

    it "refuses an ambiguous step name and lists the ids" do
      steps = create_list(:orchestration_step, 2, pipeline:, name: "twin")

      expect(run(step: "twin", inputs: %w[providers=gmail date_from=2026-12-01])).to eq(3)
      expect(err.string).to include(*steps.map { |step| step.id.to_s })
    end
  end

  describe "exit 4: refused" do
    let(:inputs) { %w[providers=gmail date_from=2026-12-01] }

    it "refuses a disabled pipeline" do
      pipeline.update!(enabled: false)

      expect(run(inputs:)).to eq(4)
      expect(Orchestration::PipelineRun.count).to eq(0)
    end

    it "refuses a pipeline with a run in progress" do
      create(:orchestration_pipeline_run, pipeline:, status: "running", heartbeat_at: Time.current)

      expect(run(inputs:)).to eq(4)
      expect(err.string).to start_with("ERROR:")
      expect(PipelineRunJob).not_to have_been_enqueued
    end

    it "refuses a disabled step" do
      step = create(:orchestration_step, pipeline:, position: 1, enabled: false)

      expect(run(step: step.id.to_s, inputs:)).to eq(4)
    end

    it "refuses a step that cannot start yet" do
      create(:orchestration_step, pipeline:, position: 1)
      second = create(:orchestration_step, pipeline:, position: 2)

      expect(run(step: second.id.to_s)).to eq(4)
    end

    context "when interactive" do
      let(:interactive) { true }
      let(:stdin) { "1\n2026-12-01\n" }

      it "checks the pipeline before it prompts" do
        pipeline.update!(enabled: false)

        expect(run).to eq(4)
        expect(err.string).not_to include("date_from")
      end

      it "checks the active run before it prompts" do
        create(:orchestration_pipeline_run, pipeline:, status: "pending")

        expect(run).to eq(4)
        expect(err.string).not_to include("date_from")
      end

      it "checks the step state before it prompts" do
        create(:orchestration_step, pipeline:, position: 1)
        second = create(:orchestration_step, pipeline:, position: 2)

        expect(run(step: second.id.to_s)).to eq(4)
        expect(err.string).not_to include("date_from")
      end
    end
  end

  describe "a single-step run" do
    it "starts the step alone" do
      step = create(:orchestration_step, pipeline:, position: 1)

      expect(run(step: step.id.to_s, inputs: %w[providers=gmail date_from=2026-12-01])).to eq(0)
      expect(last_run.target_step).to eq(step)
    end

    it "accepts a step name" do
      step = create(:orchestration_step, pipeline:, name: "extract", position: 1)

      expect(run(step: "extract", inputs: %w[providers=gmail date_from=2026-12-01])).to eq(0)
      expect(last_run.target_step).to eq(step)
    end

    it "refuses inputs for a later step of a pipeline whose first step is done" do
      create(:orchestration_step, pipeline:, position: 1)
      second = create(:orchestration_step, pipeline:, position: 2)

      expect(run(step: second.id.to_s, inputs: %w[providers=gmail])).to eq(2)
    end
  end

  describe "when interactive" do
    let(:interactive) { true }

    it "prompts only for the missing required fields, on stderr", :aggregate_failures do
      command_stdin = "2026-12-01\n"
      cmd = described_class.new(input: StringIO.new(command_stdin), output: out, error: err, interactive: true)

      expect(cmd.call(pipeline: pipeline.id.to_s, step: nil, inputs: %w[providers=gmail], inline: false)).to eq(0)

      expect(err.string).to include("date_from")
      expect(err.string).not_to include("providers")
      expect(err.string).not_to include("dry")
      expect(err.string).not_to include("topic")
      expect(out.string).not_to include("date_from")
      expect(last_run.initial_input).to include("providers" => %w[gmail], "date_from" => "2026-12-01")
    end

    it "re-asks after an invalid answer" do
      cmd = described_class.new(input: StringIO.new("later\n2026-12-01\n"), output: out, error: err, interactive: true)

      expect(cmd.call(pipeline: pipeline.id.to_s, step: nil, inputs: %w[providers=gmail], inline: false)).to eq(0)
    end

    it "exits 130 and creates no run on Ctrl-C at a prompt", :aggregate_failures do
      interrupted = stub_const("InterruptedInput", Class.new(StringIO) { def gets(*) = raise(Interrupt) }).new
      cmd = described_class.new(input: interrupted, output: out, error: err, interactive: true)

      expect(cmd.call(pipeline: pipeline.id.to_s, step: nil, inputs: %w[providers=gmail], inline: false)).to eq(130)
      expect(Orchestration::PipelineRun.count).to eq(0)
    end

    it "exits 130 and creates no run at the end of input" do
      expect(run(inputs: %w[providers=gmail])).to eq(130)

      expect(Orchestration::PipelineRun.count).to eq(0)
      expect(PipelineRunJob).not_to have_been_enqueued
    end
  end
end

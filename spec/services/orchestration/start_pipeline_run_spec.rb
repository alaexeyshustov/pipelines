require "rails_helper"

RSpec.describe Orchestration::StartPipelineRun do
  let(:schema) do
    { "type" => "object", "required" => [ "limit" ], "properties" => { "limit" => { "type" => "integer" } } }
  end
  let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }

  describe ".call" do
    it "saves the run and enqueues PipelineRunJob", :aggregate_failures do
      result = nil

      expect { result = described_class.call(pipeline:, input: { "limit" => "3" }) }
        .to change(Orchestration::PipelineRun, :count).by(1)

      run = result.pipeline_run
      expect(result.error).to be_nil
      expect(run).to have_attributes(status: "pending", triggered_by: "manual", initial_input: { "limit" => 3 })
      expect(PipelineRunJob).to have_been_enqueued.with(run.id)
    end

    it "does not enqueue with enqueue: false" do
      result = described_class.call(pipeline:, input: { "limit" => "3" }, enqueue: false)

      expect(result.pipeline_run).to be_persisted
      expect(PipelineRunJob).not_to have_been_enqueued
    end

    it "starts a single-step run for the target step" do
      step = create(:orchestration_step, pipeline:, position: 1)

      result = described_class.call(pipeline:, input: { "limit" => "3" }, target_step: step)

      expect(result.pipeline_run.target_step).to eq(step)
    end

    it "refuses invalid input with the messages and enqueues nothing", :aggregate_failures do
      result = nil

      expect { result = described_class.call(pipeline:, input: { "limit" => "many" }) }
        .not_to change(Orchestration::PipelineRun, :count)

      expect(result.pipeline_run).to be_nil
      expect(result.error).to be_a(described_class::Refused)
      expect(result.error.messages).to include(a_string_including("limit"))
      expect(PipelineRunJob).not_to have_been_enqueued
    end

    it "refuses while a run is in progress" do
      create(:orchestration_pipeline_run, pipeline:, status: "running", heartbeat_at: Time.current)

      result = described_class.call(pipeline:, input: { "limit" => "3" })

      expect(result.error).to be_a(described_class::Refused)
      expect(result.error.messages).to include(a_string_including("already"))
      expect(PipelineRunJob).not_to have_been_enqueued
    end

    it "refuses a disabled target step" do
      step = create(:orchestration_step, pipeline:, position: 1, enabled: false)

      result = described_class.call(pipeline:, input: { "limit" => "3" }, target_step: step)

      expect(result.error).to be_a(described_class::Refused)
    end
  end
end

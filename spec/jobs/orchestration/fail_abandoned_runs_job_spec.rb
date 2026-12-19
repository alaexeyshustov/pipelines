require "rails_helper"

RSpec.describe Orchestration::FailAbandonedRunsJob do
  let(:idle) { Orchestration::PipelineRun::ABANDONED_AFTER + 1.minute }

  before { allow(Rails.logger).to receive(:info) }

  it "is an application job" do
    expect(described_class).to be < ApplicationJob
  end

  describe "#perform" do
    it "fails the runs that have shown no sign of life for over the abandoned window, with their active action runs" do
      run = create(:orchestration_pipeline_run, status: "running", heartbeat_at: idle.ago)
      action_run = create(:orchestration_action_run, pipeline_run: run, status: "running")

      described_class.new.perform

      expect(run.reload).to have_attributes(status: "failed", error: Orchestration::PipelineRun::ABANDONED_ERROR)
      expect(action_run.reload).to have_attributes(status: "failed", error: Orchestration::PipelineRun::ABANDONED_ERROR)
    end

    it "leaves runs with a recent sign of life and finished runs alone" do
      fresh = create(:orchestration_pipeline_run, status: "running", heartbeat_at: 5.minutes.ago)
      stale = create(:orchestration_pipeline_run, status: "running", heartbeat_at: 30.minutes.ago)
      done = create(:orchestration_pipeline_run, status: "completed", created_at: 1.day.ago)

      described_class.new.perform

      expect(Orchestration::PipelineRun.where(id: [ fresh.id, stale.id, done.id ]).order(:id).pluck(:status))
        .to eq(%w[running running completed])
    end

    it "logs the number of runs it failed" do
      create_list(:orchestration_pipeline_run, 2, status: "running", heartbeat_at: idle.ago)

      described_class.new.perform

      expect(Rails.logger).to have_received(:info).with(/failed 2 abandoned/)
    end

    it "logs nothing when no run was abandoned" do
      create(:orchestration_pipeline_run, status: "running", heartbeat_at: 1.minute.ago)

      described_class.new.perform

      expect(Rails.logger).not_to have_received(:info)
    end
  end
end

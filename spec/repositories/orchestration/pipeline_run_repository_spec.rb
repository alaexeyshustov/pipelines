require "rails_helper"

RSpec.describe Orchestration::PipelineRunRepository do
  include ActiveSupport::Testing::TimeHelpers

  let(:run) { create(:orchestration_pipeline_run) }
  let(:now) { Time.zone.local(2026, 4, 1, 12) }

  before { travel_to now }

  it ".mark_running sets the status, the start and the first heartbeat" do
    described_class.mark_running(run)
    expect(run.reload).to have_attributes(status: "running", started_at: now, heartbeat_at: now)
  end

  it ".mark_completed sets the status and the finish" do
    described_class.mark_completed(run)
    expect(run.reload).to have_attributes(status: "completed", finished_at: now)
  end

  it ".mark_failed sets the status, the error and the finish" do
    described_class.mark_failed(run, "step 2 failed")
    expect(run.reload).to have_attributes(status: "failed", error: "step 2 failed", finished_at: now)
  end

  it ".beat stamps heartbeat_at alone, leaving updated_at" do
    updated_at = run.updated_at
    travel 1.minute
    described_class.beat(run)
    expect(run.reload).to have_attributes(heartbeat_at: now + 1.minute, updated_at:)
  end
end

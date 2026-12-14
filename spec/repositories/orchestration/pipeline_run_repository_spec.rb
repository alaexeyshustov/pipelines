require "rails_helper"

RSpec.describe Orchestration::PipelineRunRepository do
  include ActiveSupport::Testing::TimeHelpers

  let(:run) { create(:orchestration_pipeline_run, status: "pending") }
  let(:now) { Time.zone.local(2026, 4, 1, 12) }

  before { travel_to now }

  it ".claim takes a pending run and returns its token" do
    token = described_class.claim(run)
    expect(run.reload).to have_attributes(status: "running", claim_token: token, heartbeat_at: now)
    expect(token).to be_present
  end

  it ".claim returns nil for a run that cannot be claimed" do
    run.update!(status: "completed")
    expect(described_class.claim(run)).to be_nil
  end

  it ".reload refreshes the run from the database" do
    Orchestration::PipelineRun.where(id: run.id).update_all(status: "failed")
    expect(described_class.reload(run).status).to eq("failed")
  end

  context "with a claimed run" do
    let!(:token) { described_class.claim(run) }

    it ".mark_completed sets the status and the finish" do
      expect(described_class.mark_completed(run, token)).to be(true)
      expect(run.reload).to have_attributes(status: "completed", finished_at: now)
    end

    it ".mark_failed sets the status, the error and the finish" do
      expect(described_class.mark_failed(run, token, "step 2 failed")).to be(true)
      expect(run.reload).to have_attributes(status: "failed", error: "step 2 failed", finished_at: now)
    end

    it ".beat stamps heartbeat_at" do
      travel 1.minute
      expect(described_class.beat(run, token)).to be(true)
      expect(run.reload.heartbeat_at).to eq(now + 1.minute)
    end

    it "writes nothing and returns false for a token that no longer owns the run" do
      written = [ described_class.mark_completed(run, "other"), described_class.mark_failed(run, "other", "x"),
                  described_class.beat(run, "other") ]
      expect(written).to all(be(false))
      expect(run.reload).to have_attributes(status: "running", error: nil, finished_at: nil)
    end
  end
end

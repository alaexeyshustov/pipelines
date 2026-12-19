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

  describe ".fail_abandoned" do
    let(:idle) { Orchestration::PipelineRun::ABANDONED_AFTER + 1.minute }
    let!(:abandoned) { create(:orchestration_pipeline_run, status: "running", claim_token: "tok", heartbeat_at: idle.ago) }
    let(:abandoned_action) { create(:orchestration_action_run, pipeline_run: abandoned, status: "running") }

    it "fails the abandoned runs and their active action runs and returns how many runs it failed", :aggregate_failures do
      abandoned_action
      fresh = create(:orchestration_pipeline_run, status: "running", heartbeat_at: 1.minute.ago)

      count = described_class.fail_abandoned(error: "lost")

      expect(count).to eq(1)
      expect(abandoned.reload).to have_attributes(status: "failed", claim_token: nil, error: "lost")
      expect(abandoned_action.reload).to have_attributes(status: "failed", error: "lost", finished_at: now)
      expect(fresh.reload.status).to eq("running")
    end

    it "defaults the error to PipelineRun::ABANDONED_ERROR" do
      described_class.fail_abandoned

      expect(abandoned.reload.error).to eq(Orchestration::PipelineRun::ABANDONED_ERROR)
    end

    it "returns 0 when the transaction is rolled back without an error" do
      allow(Orchestration::PipelineRun).to receive(:fail_abandoned).and_raise(ActiveRecord::Rollback)

      expect(described_class.fail_abandoned).to eq(0)
    end

    it "rolls the run updates back when the action run write raises" do
      abandoned_action
      allow(Orchestration::ActionRun).to receive(:active).and_raise(ActiveRecord::StatementInvalid, "db gone")

      expect { described_class.fail_abandoned }.to raise_error(ActiveRecord::StatementInvalid, /db gone/)

      expect(abandoned.reload).to have_attributes(status: "running", claim_token: "tok", error: nil, finished_at: nil)
      expect(abandoned_action.reload.status).to eq("running")
    end

    # Transactional specs would hide the sweep's own transaction, so this one commits for real and cleans up after.
    context "when the test does not wrap the example in a transaction" do
      self.use_transactional_tests = false

      after do
        abandoned.pipeline.destroy
      end

      it "holds the write lock once it has read the ids, so a concurrent resume cannot slip in before the update" do
        blocked = nil
        reader = lambda do |*, payload|
          next if blocked || payload[:name] == "SCHEMA" || !payload[:sql].match?(/\ASELECT .*FROM "orchestration_pipeline_runs"/)

          blocked = write_from_another_connection(abandoned.id)
        end

        ActiveSupport::Notifications.subscribed(reader, "sql.active_record") { described_class.fail_abandoned }

        expect(blocked).to be_a(ActiveRecord::StatementTimeout)
      end

      def write_from_another_connection(id) # rubocop:disable Metrics/MethodLength
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            connection.execute("PRAGMA busy_timeout = 0")
            Orchestration::PipelineRun.where(id:).update_all(status: "pending")
            nil
          rescue ActiveRecord::ActiveRecordError => e
            e
          ensure
            connection.execute("PRAGMA busy_timeout = 15000")
          end
        end.value
      end
    end
  end
end

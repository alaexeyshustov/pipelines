require "rails_helper"

RSpec.describe SchedulerJob do
  let(:cron_expression) { "* * * * *" } # every minute

  describe "#perform" do
    context "when a pipeline is enabled with a cron_expression and is due" do
      let!(:pipeline) do
        p = create(:orchestration_pipeline, enabled: true, cron_expression: cron_expression)
        p.update_column(:created_at, 2.hours.ago)
        p
      end

      it "creates a pending pipeline run attributed to the pipeline" do
        described_class.new.perform

        run = Orchestration::PipelineRun.last
        expect(run.pipeline).to eq(pipeline)
        expect(run.triggered_by).to eq("schedule")
        expect(run.status).to eq("pending")
      end

      it "enqueues PipelineRunJob for the created run" do
        expect { described_class.new.perform }
          .to(have_enqueued_job(PipelineRunJob).with { |id| expect(id).to eq(Orchestration::PipelineRun.last.id) })
      end
    end

    context "when a pipeline is disabled" do
      it "does not enqueue a run" do
        create(:orchestration_pipeline, enabled: false, cron_expression: cron_expression)

        expect {
          described_class.new.perform
        }.to not_change(Orchestration::PipelineRun, :count).and not_have_enqueued_job(PipelineRunJob)
      end
    end

    context "when a pipeline has no cron_expression" do
      it "does not enqueue a run" do
        create(:orchestration_pipeline, enabled: true, cron_expression: nil)

        expect {
          described_class.new.perform
        }.to not_change(Orchestration::PipelineRun, :count).and not_have_enqueued_job(PipelineRunJob)
      end
    end

    context "when a pipeline already has a running run" do
      it "does not enqueue another run" do
        pipeline = create(:orchestration_pipeline, enabled: true, cron_expression: cron_expression)
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running")

        expect {
          described_class.new.perform
        }.to not_change(Orchestration::PipelineRun, :count).and not_have_enqueued_job(PipelineRunJob)
      end
    end

    context "when a pipeline's active run may have died" do
      let!(:pipeline) do
        create(:orchestration_pipeline, enabled: true, cron_expression: cron_expression).tap { |p| p.update_column(:created_at, 2.hours.ago) }
      end

      it "does not schedule while the run's heartbeat is recent" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 1.hour.ago, heartbeat_at: 1.minute.ago)

        expect { described_class.new.perform }
          .to not_change(Orchestration::PipelineRun, :count).and not_have_enqueued_job(PipelineRunJob)
      end

      it "schedules when the run's heartbeat is stale" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago)

        expect { described_class.new.perform }.to change(Orchestration::PipelineRun, :count).by(1).and have_enqueued_job(PipelineRunJob)
      end

      it "falls back to started_at without a heartbeat: recent blocks" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 5.minutes.ago)

        expect { described_class.new.perform }.not_to change(Orchestration::PipelineRun, :count)
      end

      it "falls back to started_at without a heartbeat: stale does not block" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 11.minutes.ago)

        expect { described_class.new.perform }.to change(Orchestration::PipelineRun, :count).by(1)
      end

      it "falls back to created_at when the run never started: a stale pending run does not block" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending", created_at: 11.minutes.ago)

        expect { described_class.new.perform }.to change(Orchestration::PipelineRun, :count).by(1)
      end

      it "still issues a fixed number of queries with the stale check" do
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", heartbeat_at: 1.minute.ago)
        query_count = 0
        counter = ->(*, **) { query_count += 1 }

        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.new.perform }

        expect(query_count).to be <= 12
      end
    end

    context "when a pipeline already has a pending run" do
      it "does not enqueue another run" do
        pipeline = create(:orchestration_pipeline, enabled: true, cron_expression: cron_expression)
        pipeline.update_column(:created_at, 2.hours.ago)
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending")

        expect { described_class.new.perform }
          .to not_change(Orchestration::PipelineRun, :count).and not_have_enqueued_job(PipelineRunJob)
      end
    end

    context "when the latest run failed and the next tick is in the future" do
      it "does not re-run the pipeline" do
        pipeline = create(:orchestration_pipeline, enabled: true, cron_expression: "0 0 * * *")
        pipeline.update_column(:created_at, 3.days.ago)
        create(:orchestration_pipeline_run, pipeline: pipeline, status: "failed", finished_at: Time.current)

        expect { described_class.new.perform }.not_to change(Orchestration::PipelineRun, :count)
      end
    end

    context "with multiple due pipelines" do
      it "issues a fixed number of queries regardless of pipeline count" do
        3.times do
          p = create(:orchestration_pipeline, enabled: true, cron_expression: cron_expression)
          p.update_column(:created_at, 2.hours.ago)
        end

        # 3 constant read queries (active ids, latest finished, pipeline load)
        # + 1 INSERT per due pipeline — no per-pipeline read queries (no N+1)
        query_count = 0
        counter = ->(*, **) { query_count += 1 }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          described_class.new.perform
        end

        # 16 would be the N+1 count (old impl); ceiling here ensures reads stay constant
        expect(query_count).to be <= 12
      end
    end

    context "when the next tick is in the future" do
      it "does not enqueue a run" do
        # Use an expression that only runs at midnight, so next run is in the future
        pipeline = create(:orchestration_pipeline, enabled: true, cron_expression: "0 0 * * *")
        # Simulate a completed run that just finished now, so next run is tomorrow midnight
        create(:orchestration_pipeline_run,
               pipeline: pipeline,
               status: "completed",
               finished_at: Time.current)

        expect {
          described_class.new.perform
        }.not_to change(Orchestration::PipelineRun, :count)
      end
    end
  end

  # GH #179
  describe "#perform with single-step runs" do
    include ActiveSupport::Testing::TimeHelpers

    before { travel_to Time.zone.local(2026, 5, 1, 12, 0, 30) } # mid-minute: a run finished seconds ago is not yet due

    let!(:pipeline) do
      create(:orchestration_pipeline, enabled: true, cron_expression: "* * * * *").tap { |p| p.update_column(:created_at, 2.hours.ago) }
    end

    it "is not delayed by a recently finished single-step run" do
      step = create(:orchestration_step, pipeline:, position: 1)
      create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step,
                                          started_at: 10.seconds.ago, finished_at: 5.seconds.ago)

      expect { described_class.new.perform }.to change(Orchestration::PipelineRun.full, :count).by(1)
                                            .and have_enqueued_job(PipelineRunJob)
    end

    it "still waits for the next tick after a recently finished full run" do
      create(:orchestration_pipeline_run, pipeline:, status: "completed", started_at: 10.seconds.ago, finished_at: 5.seconds.ago)

      expect { described_class.new.perform }.not_to change(Orchestration::PipelineRun, :count)
    end
  end
end

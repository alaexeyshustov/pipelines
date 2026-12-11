require 'rails_helper'

RSpec.describe PipelineRunJob do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  it 'delegates to Orchestration::PipelineRunner' do
    pipeline_run = create(:orchestration_pipeline_run)

    described_class.perform_now(pipeline_run.id)

    expect(pipeline_run.reload.status).to eq("completed")
  end

  # GH #185: resumable, idempotent, single-flight runs. Service steps with a recording executor stand in for work.
  context 'with a two-step pipeline of recording service actions' do
    let(:sync)     { Orchestration::Executors::DriveDocumentsSync }
    let(:calls)    { [] }
    let(:pipeline) { create(:orchestration_pipeline) }
    let(:step_one) { create(:orchestration_step, pipeline:, name: "one", position: 1) }
    let(:step_two) { create(:orchestration_step, pipeline:, name: "two", position: 2) }
    let!(:sa_one)  { add_step_action(step_one, "s1") }
    let!(:sa_two)  { add_step_action(step_two, "s2") } # rubocop:disable RSpec/LetSetup

    before do
      allow(sync).to receive(:call) do |**input|
        calls << input
        { "tag" => input[:tag] }
      end
    end

    def add_step_action(step, tag)
      create(:orchestration_step_action, step:, output_key: "out_#{tag}",
                                         action: create(:orchestration_action, :service_kind, agent_class: sync.name),
                                         input_mapping: { "tag" => { "value" => tag } })
    end

    def called_tags = calls.pluck(:tag)

    def run_with(**attributes) = create(:orchestration_pipeline_run, pipeline:, **attributes)

    def stale_attributes = { status: "running", started_at: 30.minutes.ago, heartbeat_at: 20.minutes.ago }

    def fresh_attributes = { status: "running", started_at: 30.minutes.ago, heartbeat_at: 1.minute.ago }

    describe 'a run that is already finished' do
      it 'is a no-op for a completed run' do
        run = run_with(status: "completed")

        expect { described_class.perform_now(run.id) }.not_to change(Orchestration::ActionRun, :count)

        expect(run.reload.status).to eq("completed")
        expect(calls).to be_empty
      end

      it 'is a no-op for a failed run and leaves its error' do
        run = run_with(status: "failed", error: "earlier")

        expect { described_class.perform_now(run.id) }.not_to change(Orchestration::ActionRun, :count)

        expect(run.reload).to have_attributes(status: "failed", error: "earlier")
        expect(calls).to be_empty
      end
    end

    describe 'a run another worker is processing (Busy)' do
      it 'schedules a retry after STALE_AFTER plus a minute and executes nothing', :aggregate_failures do
        run = run_with(**fresh_attributes)

        freeze_time do
          expect { described_class.perform_now(run.id) }.to have_enqueued_job(described_class).with(run.id)

          scheduled = ActiveJob::Base.queue_adapter.enqueued_jobs.last[:at]
          base = Orchestration::PipelineRun::STALE_AFTER + 1.minute
          expect(scheduled).to be_between((Time.current + base).to_f - 1, (Time.current + (base * 1.5)).to_f + 1)
        end
        expect(calls).to be_empty
        expect(run.reload.status).to eq("running")
      end

      it 'gives up after 3 attempts, logs, and does not mark the run failed', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        run = run_with(**fresh_attributes)
        allow(Orchestration::PipelineRunner).to receive(:new).and_call_original
        queue_adapter = ActiveJob::Base.queue_adapter
        queue_adapter.perform_enqueued_jobs = true
        queue_adapter.perform_enqueued_at_jobs = true

        expect { described_class.perform_later(run.id) }.not_to raise_error

        expect(Orchestration::PipelineRunner).to have_received(:new).exactly(3).times
        expect(run.reload).to have_attributes(status: "running", error: nil)
        expect(calls).to be_empty
      ensure
        queue_adapter.perform_enqueued_jobs = false
        queue_adapter.perform_enqueued_at_jobs = false
      end
    end

    describe 'a run whose claim was taken over (Superseded)' do
      it 'is discarded: no error, no retry' do
        run = run_with
        runner = stub_const("SupersededRunner", Class.new { def run = raise(Orchestration::PipelineRunner::Superseded) }).new
        allow(Orchestration::PipelineRunner).to receive(:new).and_return(runner)

        expect { described_class.perform_now(run.id) }.not_to raise_error
        expect(described_class).not_to have_been_enqueued
      end
    end

    describe 're-performing a run whose worker died' do
      it 'runs only the steps that did not complete', :aggregate_failures do
        run = run_with(**stale_attributes)
        done = create(:orchestration_action_run, pipeline_run: run, step_action: sa_one, status: "completed",
                                                 output: { "tag" => "s1" })

        described_class.perform_now(run.id)

        expect(called_tags).to eq(%w[s2])
        expect(run.reload.status).to eq("completed")
        expect(done.reload.status).to eq("completed")
        expect(Orchestration::ActionRun.where(pipeline_run: run).count).to eq(2)
      end
    end

    describe 'the same run enqueued twice' do
      it 'performs the work once and leaves one ActionRun per step action, completed' do
        run = run_with(status: "pending")
        2.times { described_class.perform_later(run.id) }

        Prosopite.pause { perform_enqueued_jobs } # the same run is performed twice on purpose

        expect(called_tags).to eq(%w[s1 s2])
        expect(Orchestration::ActionRun.where(pipeline_run: run).group(:step_action_id).count.values).to eq([ 1, 1 ])
        expect(run.reload.status).to eq("completed")
      end
    end

    describe 'resuming a failed run (AC1, AC2, AC3)' do
      let(:failing) { { on: "s2" } }

      before do
        allow(sync).to receive(:call) do |**input|
          calls << input
          raise "boom" if input[:tag] == failing[:on]

          { "tag" => input[:tag] }
        end
      end

      def fail_first_attempt
        run = run_with(status: "pending")
        described_class.perform_now(run.id)
        run
      end

      it 'fails the first attempt at step two, then re-runs only that step after #resume', :aggregate_failures do
        run = fail_first_attempt
        failing[:on] = nil

        expect(run.reload.status).to eq("failed")
        expect(run.resume).to be(true)
        described_class.perform_now(run.id)

        expect(called_tags).to eq(%w[s1 s2 s2])
        expect(run.reload).to have_attributes(status: "completed", error: nil)
        expect(run.finished_at).to be_present
        expect(run.action_runs.pluck(:status)).to all(eq("completed"))
      end

      it 'reuses the ActionRun rows of the first attempt' do
        run = fail_first_attempt
        first_ids = run.action_runs.order(:id).ids
        failing[:on] = nil

        run.resume
        described_class.perform_now(run.id)

        expect(run.action_runs.order(:id).ids).to eq(first_ids)
      end

      it 'keeps the completed step output and started_at across the resume', :aggregate_failures do
        run = fail_first_attempt
        started = run.reload.started_at
        kept = run.action_runs.find_by!(step_action: sa_one)
        failing[:on] = nil

        run.resume
        described_class.perform_now(run.id)

        expect(kept.reload).to have_attributes(status: "completed", output: { "tag" => "s1" })
        expect(run.reload.started_at).to eq(started)
      end

      it 'keeps the run failed when the resumed attempt fails again, without a third execution of step one', :aggregate_failures do
        run = fail_first_attempt

        run.resume
        described_class.perform_now(run.id)

        expect(called_tags).to eq(%w[s1 s2 s2])
        expect(run.reload).to have_attributes(status: "failed", error: "boom")
      end

      it 'refuses to resume while performing; a second perform of the finished run is a no-op', :aggregate_failures do
        run = fail_first_attempt
        failing[:on] = nil
        run.resume
        described_class.perform_now(run.id)

        expect(described_class.perform_now(run.id)).to be_nil
        expect(run.resume).to be(false)
        expect(called_tags).to eq(%w[s1 s2 s2])
      end
    end

    describe 'a stale run blocked by another live run of the pipeline' do
      it 'is dropped without an error, a retry or any work', :aggregate_failures do
        stale = run_with(**stale_attributes)
        live = run_with(**fresh_attributes)

        expect { described_class.perform_now(stale.id) }.not_to raise_error

        expect(described_class).not_to have_been_enqueued
        expect(calls).to be_empty
        expect(stale.reload).to have_attributes(status: "running", claim_token: nil)
        expect(live.reload.status).to eq("running")
      end
    end

    describe 'a Busy retry once the other worker has finished' do
      it 'is a no-op', :aggregate_failures do
        run = run_with(**fresh_attributes)
        freeze_time do
          expect { described_class.perform_now(run.id) }.to have_enqueued_job(described_class)
        end
        run.update_columns(status: "completed")

        expect { described_class.perform_now(run.id) }.not_to raise_error

        expect(calls).to be_empty
        expect(run.reload.status).to eq("completed")
      end
    end
  end
end

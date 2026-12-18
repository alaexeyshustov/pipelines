require 'rails_helper'

RSpec.describe Orchestration::PipelineRun do
  include ActiveSupport::Testing::TimeHelpers

  it { expect(described_class.table_name).to eq("orchestration_pipeline_runs") }

  describe 'validations' do
    it 'is valid with required attributes' do
      run = build(:orchestration_pipeline_run)
      expect(run).to be_valid
    end

    it_behaves_like 'requires attribute', :status, :orchestration_pipeline_run
    it_behaves_like 'rejects invalid attribute value', :status, :orchestration_pipeline_run, 'invalid'
    it_behaves_like 'accepts valid statuses', :orchestration_pipeline_run, %w[pending running completed failed]
    it_behaves_like 'rejects invalid attribute value', :triggered_by, :orchestration_pipeline_run, 'robot'

    it 'accepts nil triggered_by' do
      run = build(:orchestration_pipeline_run, triggered_by: nil)
      expect(run).to be_valid
    end

    it 'contains expected STATUSES' do
      expect(Orchestration::PipelineRun::STATUSES).to eq(%w[pending running completed failed])
    end

    it 'contains expected ACTIVE_STATUSES' do
      expect(Orchestration::PipelineRun::ACTIVE_STATUSES).to eq(%w[pending running])
    end
  end

  describe '.recent_first' do
    it 'orders runs newest first by created_at' do
      older = create(:orchestration_pipeline_run, created_at: 2.days.ago)
      newer = create(:orchestration_pipeline_run, created_at: 1.hour.ago)
      expect(described_class.recent_first.to_a).to eq([ newer, older ])
    end
  end

  describe '.in_progress' do
    it 'returns pending and running runs and excludes completed and failed' do
      pending = create(:orchestration_pipeline_run, status: 'pending')
      running = create(:orchestration_pipeline_run, status: 'running')
      completed = create(:orchestration_pipeline_run, status: 'completed')
      failed = create(:orchestration_pipeline_run, status: 'failed')
      result = described_class.in_progress.to_a
      expect(result).to include(pending, running)
      expect(result).not_to include(completed, failed)
    end
  end

  describe 'STALE_AFTER' do
    it 'is 10 minutes' do
      expect(described_class::STALE_AFTER).to eq(10.minutes)
    end
  end

  describe '.blocking' do
    it 'includes an in-progress run with a recent heartbeat, however old it started' do
      run = create(:orchestration_pipeline_run, status: 'running', started_at: 3.hours.ago, heartbeat_at: 2.minutes.ago)
      expect(described_class.blocking).to include(run)
    end

    it 'excludes an in-progress run whose heartbeat is older than STALE_AFTER, however recently it started' do
      run = create(:orchestration_pipeline_run, status: 'running', started_at: 1.minute.ago, heartbeat_at: 11.minutes.ago)
      expect(described_class.blocking).not_to include(run)
    end

    it 'falls back to started_at when there is no heartbeat' do
      recent = create(:orchestration_pipeline_run, status: 'running', started_at: 5.minutes.ago)
      stale = create(:orchestration_pipeline_run, status: 'running', started_at: 11.minutes.ago)
      expect(described_class.blocking).to include(recent)
      expect(described_class.blocking).not_to include(stale)
    end

    it 'falls back to created_at when there is neither a heartbeat nor started_at' do
      recent = create(:orchestration_pipeline_run, status: 'pending', created_at: 5.minutes.ago)
      stale = create(:orchestration_pipeline_run, status: 'pending', created_at: 11.minutes.ago)
      expect(described_class.blocking).to include(recent)
      expect(described_class.blocking).not_to include(stale)
    end

    it 'prefers the heartbeat to started_at and created_at' do
      run = create(:orchestration_pipeline_run, status: 'running', created_at: 2.hours.ago, started_at: 2.hours.ago, heartbeat_at: 1.minute.ago)
      expect(described_class.blocking).to include(run)
    end

    it 'excludes completed and failed runs even with a recent heartbeat' do
      done = create(:orchestration_pipeline_run, status: 'completed', heartbeat_at: 1.minute.ago)
      failed = create(:orchestration_pipeline_run, status: 'failed', heartbeat_at: 1.minute.ago)
      expect(described_class.blocking).not_to include(done, failed)
    end

    it 'is a relation that composes with where' do
      pipeline = create(:orchestration_pipeline)
      mine = create(:orchestration_pipeline_run, pipeline:, status: 'running', heartbeat_at: 1.minute.ago)
      create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)
      expect(described_class.where(pipeline:).blocking).to eq([ mine ])
    end
  end

  describe 'stale / resumable / claimable (GH #185)' do
    def stale_run(status: 'running', **attrs)
      create(:orchestration_pipeline_run, status:, started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago, **attrs)
    end

    def fresh_run(status: 'running', **attrs)
      create(:orchestration_pipeline_run, status:, started_at: 1.hour.ago, heartbeat_at: 1.minute.ago, **attrs)
    end

    describe '.stale' do
      it 'includes an in-progress run whose heartbeat is older than STALE_AFTER' do
        run = stale_run
        expect(described_class.stale).to include(run)
      end

      it 'excludes an in-progress run with a recent heartbeat, however old it started' do
        run = fresh_run
        expect(described_class.stale).not_to include(run)
      end

      it 'excludes a run whose heartbeat is exactly STALE_AFTER old (it still blocks)' do
        freeze_time do
          run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: described_class::STALE_AFTER.ago)
          expect(described_class.stale).not_to include(run)
          expect(described_class.blocking).to include(run)
        end
      end

      it 'includes a run one second past STALE_AFTER' do
        freeze_time do
          run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: (described_class::STALE_AFTER + 1.second).ago)
          expect(described_class.stale).to include(run)
        end
      end

      it 'falls back to started_at, then created_at, when there is no heartbeat' do
        old_start = create(:orchestration_pipeline_run, status: 'running', started_at: 11.minutes.ago)
        new_start = create(:orchestration_pipeline_run, status: 'running', started_at: 5.minutes.ago)
        old_created = create(:orchestration_pipeline_run, status: 'pending', created_at: 11.minutes.ago)
        new_created = create(:orchestration_pipeline_run, status: 'pending', created_at: 5.minutes.ago)

        expect(described_class.stale).to contain_exactly(old_start, old_created)
        expect(described_class.stale).not_to include(new_start, new_created)
      end

      it 'excludes completed and failed runs' do
        done = stale_run(status: 'completed')
        failed = stale_run(status: 'failed')
        expect(described_class.stale).not_to include(done, failed)
      end

      it 'is exactly the in-progress runs that are not blocking' do
        runs = [ stale_run, fresh_run, stale_run(status: 'pending'), fresh_run(status: 'pending'), stale_run(status: 'failed') ]
        expect(described_class.stale.to_a).to match_array(described_class.in_progress.to_a - described_class.blocking.to_a)
        expect(runs).to all(be_persisted)
      end
    end

    describe '.resumable' do
      it 'is failed runs and stale in-progress runs' do
        failed = fresh_run(status: 'failed')
        stale = stale_run
        stale_pending = stale_run(status: 'pending')
        active = fresh_run
        pending = fresh_run(status: 'pending')
        done = fresh_run(status: 'completed')

        expect(described_class.resumable).to contain_exactly(failed, stale, stale_pending)
        expect(described_class.resumable).not_to include(active, pending, done)
      end
    end

    describe '.claimable' do
      it 'is pending runs and stale running runs' do
        pending = fresh_run(status: 'pending')
        stale_pending = stale_run(status: 'pending')
        stale = stale_run
        active = fresh_run
        failed = stale_run(status: 'failed')
        done = fresh_run(status: 'completed')

        expect(described_class.claimable).to contain_exactly(pending, stale_pending, stale)
        expect(described_class.claimable).not_to include(active, failed, done)
      end
    end

    describe '#stale?' do
      it 'is true for an in-progress run past STALE_AFTER and false for a fresh one' do
        expect(stale_run).to be_stale
        expect(fresh_run).not_to be_stale
      end

      it 'is false at exactly STALE_AFTER and true just past it' do
        freeze_time do
          at_limit = build(:orchestration_pipeline_run, status: 'running', heartbeat_at: described_class::STALE_AFTER.ago)
          past = build(:orchestration_pipeline_run, status: 'running', heartbeat_at: (described_class::STALE_AFTER + 1.second).ago)
          expect(at_limit).not_to be_stale
          expect(past).to be_stale
        end
      end

      it 'falls back to started_at and then created_at' do
        expect(build(:orchestration_pipeline_run, status: 'running', started_at: 11.minutes.ago)).to be_stale
        expect(build(:orchestration_pipeline_run, status: 'running', started_at: 1.minute.ago)).not_to be_stale
        expect(create(:orchestration_pipeline_run, status: 'pending', created_at: 11.minutes.ago)).to be_stale
      end

      it 'is false for a pending run that was never started and was created recently' do
        expect(create(:orchestration_pipeline_run, status: 'pending')).not_to be_stale
      end

      it 'is false for completed and failed runs, however old' do
        expect(stale_run(status: 'completed')).not_to be_stale
        expect(stale_run(status: 'failed')).not_to be_stale
      end
    end

    describe '#resumable?' do
      it 'is true for failed and stale in-progress runs' do
        expect(fresh_run(status: 'failed')).to be_resumable
        expect(stale_run).to be_resumable
      end

      it 'is false for active non-stale and completed runs' do
        expect(fresh_run).not_to be_resumable
        expect(fresh_run(status: 'pending')).not_to be_resumable
        expect(fresh_run(status: 'completed')).not_to be_resumable
      end
    end
  end

  describe '.claim (GH #185)' do
    def stale_run(status: 'running', **attrs)
      create(:orchestration_pipeline_run, status:, started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago, **attrs)
    end

    it 'claims a pending run: returns a token and marks the run running under it' do
      run = create(:orchestration_pipeline_run, status: 'pending')

      token = described_class.claim(run.id)

      expect(token).to be_present
      expect(run.reload).to have_attributes(status: 'running', claim_token: token)
    end

    it 'stamps heartbeat_at and started_at on a never-started run' do
      run = create(:orchestration_pipeline_run, status: 'pending')

      travel_to(Time.zone.local(2026, 4, 1, 12)) { described_class.claim(run.id) }

      expect(run.reload).to have_attributes(heartbeat_at: Time.zone.local(2026, 4, 1, 12),
                                           started_at: Time.zone.local(2026, 4, 1, 12))
    end

    it 'keeps an existing started_at (coalesce) and clears error and finished_at' do
      started = Time.zone.local(2026, 3, 1, 9)
      run = create(:orchestration_pipeline_run, status: 'pending', started_at: started, error: 'boom', finished_at: 1.hour.ago)

      described_class.claim(run.id)

      expect(run.reload).to have_attributes(started_at: started, error: nil, finished_at: nil)
    end

    it 'claims a stale running run, replacing the previous token' do
      run = stale_run(claim_token: 'dead-worker')

      token = described_class.claim(run.id)

      expect(token).to be_present.and(satisfy { |t| t != 'dead-worker' })
      expect(run.reload).to have_attributes(status: 'running', claim_token: token)
      expect(run.heartbeat_at).to be > 1.minute.ago
    end

    it 'issues a different token per claim' do
      runs = [ create(:orchestration_pipeline_run), create(:orchestration_pipeline_run) ]
      tokens = Prosopite.pause { runs.map { |run| described_class.claim(run.id) } } # two claims on purpose
      expect(tokens.uniq.size).to eq(2)
    end

    it 'returns nil for a running run with a fresh heartbeat and leaves it untouched' do
      run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago, claim_token: 'mine')

      expect(described_class.claim(run.id)).to be_nil
      expect(run.reload.claim_token).to eq('mine')
    end

    it 'returns nil for completed and failed runs without changing them' do
      done = create(:orchestration_pipeline_run, status: 'completed')
      failed = create(:orchestration_pipeline_run, status: 'failed', error: 'x')

      claims = Prosopite.pause { [ described_class.claim(done.id), described_class.claim(failed.id) ] } # two claims on purpose

      expect(claims).to eq([ nil, nil ])
      expect(done.reload.status).to eq('completed')
      expect(failed.reload).to have_attributes(status: 'failed', error: 'x')
    end

    it 'returns nil when another blocking run of the same pipeline exists' do
      pipeline = create(:orchestration_pipeline)
      other = create(:orchestration_pipeline_run, pipeline:, status: 'running', heartbeat_at: 1.minute.ago)
      run = create(:orchestration_pipeline_run, pipeline:, status: 'pending')

      expect(described_class.claim(run.id)).to be_nil
      expect(run.reload.status).to eq('pending')
      expect(other.reload.status).to eq('running')
    end

    it 'is not blocked by a stale run, a finished run, or a run of another pipeline' do
      pipeline = create(:orchestration_pipeline)
      stale_run(pipeline:)
      create(:orchestration_pipeline_run, pipeline:, status: 'failed')
      create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)
      run = create(:orchestration_pipeline_run, pipeline:, status: 'pending')

      expect(described_class.claim(run.id)).to be_present
    end

    it 'leaves other runs untouched, including pending ones of other pipelines', :aggregate_failures do
      other = create(:orchestration_pipeline_run, status: 'pending')
      run = create(:orchestration_pipeline_run, status: 'pending')

      described_class.claim(run.id)

      expect(other.reload).to have_attributes(status: 'pending', claim_token: nil, heartbeat_at: nil)
    end

    it 'lets only one of two successive claims on the same run win' do
      run = create(:orchestration_pipeline_run, status: 'pending')

      first = described_class.claim(run.id)
      second = described_class.claim(run.id)

      expect(first).to be_present
      expect(second).to be_nil
      expect(run.reload.claim_token).to eq(first)
    end

    it 'returns nil for an unknown id' do
      expect(described_class.claim(0)).to be_nil
    end
  end

  describe '#owned_update (GH #185)' do
    let(:run) { create(:orchestration_pipeline_run, status: 'running', claim_token: 'mine') }

    it 'updates and returns true when the token matches' do
      expect(run.owned_update('mine', status: 'completed', finished_at: Time.zone.local(2026, 4, 1))).to be(true)
      expect(run.reload).to have_attributes(status: 'completed', finished_at: Time.zone.local(2026, 4, 1))
    end

    it 'changes nothing and returns false when the token differs' do
      expect(run.owned_update('theirs', status: 'completed')).to be(false)
      expect(run.reload.status).to eq('running')
    end

    it 'assigns the attributes in memory without leaving the record dirty, and bumps updated_at' do
      travel_to(Time.zone.local(2026, 4, 2, 8)) { run.owned_update('mine', status: 'failed', error: 'boom') }

      expect(run).to have_attributes(status: 'failed', error: 'boom', changed?: false)
      expect(run.reload.updated_at).to eq(Time.zone.local(2026, 4, 2, 8))
    end

    it 'leaves the in-memory record and updated_at alone when the token differs' do
      before_update = run.reload.updated_at

      run.owned_update('theirs', status: 'failed')

      expect(run).to have_attributes(status: 'running', changed?: false)
      expect(run.reload.updated_at).to eq(before_update)
    end

    it 'does not touch other runs, even with the same token' do
      other = create(:orchestration_pipeline_run, status: 'running', claim_token: 'mine')

      run.owned_update('mine', status: 'completed')

      expect(other.reload.status).to eq('running')
    end

    it 'returns false after another claim took over the run' do
      described_class.where(id: run.id).update_all(claim_token: 'taken-over')

      expect(run.owned_update('mine', status: 'failed')).to be(false)
      expect(run.reload.status).to eq('running')
    end
  end

  describe '#resume (GH #185)' do
    def stale_run(status: 'running', **attrs)
      create(:orchestration_pipeline_run, status:, started_at: 1.hour.ago, heartbeat_at: 11.minutes.ago, **attrs)
    end

    it 'resets a failed run to pending, clearing error and finished_at and stamping heartbeat_at' do
      run = create(:orchestration_pipeline_run, status: 'failed', error: 'boom', finished_at: 5.minutes.ago)

      expect(run.resume).to be(true)

      expect(run.reload).to have_attributes(status: 'pending', error: nil, finished_at: nil)
      expect(run.heartbeat_at).to be > 1.minute.ago
    end

    it 'resumes a stale running run' do
      run = stale_run

      expect(run.resume).to be(true)
      expect(run.reload.status).to eq('pending')
    end

    it 'clears the claim token of a stale running run so the old worker can no longer write', :aggregate_failures do
      run = stale_run(claim_token: 'old-worker')

      expect(run.resume).to be(true)

      expect(run.reload.claim_token).to be_nil
      expect(run.owned_update('old-worker', status: 'failed', error: 'late write')).to be(false)
      expect(run.reload).to have_attributes(status: 'pending', error: nil)
    end

    it 'leaves a resumed failed run without a claim token' do
      run = create(:orchestration_pipeline_run, status: 'failed', claim_token: 'old-worker')

      run.resume

      expect(run.reload.claim_token).to be_nil
    end

    it 'keeps started_at' do
      started = Time.zone.local(2026, 3, 1, 9)
      run = create(:orchestration_pipeline_run, status: 'failed', started_at: started)

      run.resume

      expect(run.reload.started_at).to eq(started)
    end

    it 'does not enqueue a job' do
      run = create(:orchestration_pipeline_run, status: 'failed')

      expect { run.resume }.not_to have_enqueued_job
    end

    it 'refuses an active run with a fresh heartbeat and adds an error' do
      run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)

      expect(run.resume).to be(false)
      expect(run.errors).not_to be_empty
      expect(run.reload.status).to eq('running')
    end

    it 'refuses a completed run' do
      run = create(:orchestration_pipeline_run, status: 'completed')

      expect(run.resume).to be(false)
      expect(run.errors).not_to be_empty
      expect(run.reload.status).to eq('completed')
    end

    it 'refuses when another blocking run of the same pipeline exists' do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline:, status: 'running', heartbeat_at: 1.minute.ago)
      run = create(:orchestration_pipeline_run, pipeline:, status: 'failed')

      expect(run.resume).to be(false)
      expect(run.errors).not_to be_empty
      expect(run.reload.status).to eq('failed')
    end

    it 'is not blocked by a run of another pipeline' do
      create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)
      run = create(:orchestration_pipeline_run, status: 'failed')

      expect(run.resume).to be(true)
    end

    it 'explains refusing a completed run' do
      run = create(:orchestration_pipeline_run, status: 'completed')

      run.resume

      expect(run.errors.full_messages).to eq([ 'A completed run cannot be resumed.' ])
    end

    it 'explains refusing a run that another live run of the pipeline blocks' do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline:, status: 'running', heartbeat_at: 1.minute.ago)
      run = create(:orchestration_pipeline_run, pipeline:, status: 'failed')

      run.resume

      expect(run.errors.full_messages).to eq([ 'Another run of this pipeline is in progress.' ])
    end

    it 'explains refusing a run that is still active' do
      run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)

      run.resume

      expect(run.errors.full_messages).to eq([ 'The run is still active.' ])
    end

    it 'resets only the run itself: its action runs and other runs stay as they are', :aggregate_failures do
      run = create(:orchestration_pipeline_run, status: 'failed', error: 'boom')
      action_run = create(:orchestration_action_run, pipeline_run: run, status: 'failed', error: 'x')
      other = create(:orchestration_pipeline_run, status: 'failed', error: 'other')

      run.resume

      expect(action_run.reload).to have_attributes(status: 'failed', error: 'x')
      expect(other.reload).to have_attributes(status: 'failed', error: 'other')
    end

    it 'succeeds only once: a second call finds the run already pending and returns false' do
      run = create(:orchestration_pipeline_run, status: 'failed')

      results = Prosopite.pause { [ run.resume, described_class.find(run.id).resume ] } # resumed twice on purpose

      expect(results).to eq([ true, false ])
    end

    it 'loses the race to a claim made after the run was loaded' do
      run = stale_run
      loaded_earlier = described_class.find(run.id)

      described_class.claim(run.id)

      expect(loaded_earlier.resume).to be(false)
      expect(run.reload.status).to eq('running')
    end
  end

  describe 'heartbeat_at' do
    it 'is nil until a run beats' do
      expect(create(:orchestration_pipeline_run).heartbeat_at).to be_nil
    end
  end

  describe 'associations' do
    it 'destroys action_runs when pipeline_run is destroyed' do
      pipeline_run = create(:orchestration_pipeline_run)
      step = create(:orchestration_step)
      step_action = create(:orchestration_step_action, step: step, position: 1)
      create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: step_action)
      expect { pipeline_run.destroy }.to change(Orchestration::ActionRun, :count).by(-1)
    end
  end

  # GH #179: single-step runs.
  describe "single-step runs" do
    let(:pipeline) { create(:orchestration_pipeline) }
    let(:step) { create(:orchestration_step, pipeline:, position: 1) }

    it "has no target step or source run by default" do
      run = create(:orchestration_pipeline_run, pipeline:)

      expect(run).to have_attributes(target_step: nil, source_run: nil)
    end

    it "stores a target step and a source run" do
      source = create(:orchestration_pipeline_run, pipeline:, status: "completed")
      run = create(:orchestration_pipeline_run, pipeline:, target_step: step, source_run: source)

      expect(run.reload).to have_attributes(target_step: step, source_run: source)
    end

    describe ".full and .single_step" do
      let!(:full_run) { create(:orchestration_pipeline_run, pipeline:) }
      let!(:single_run) { create(:orchestration_pipeline_run, pipeline:, target_step: step) }

      it "separates the runs by whether they have a target step" do
        expect(described_class.full).to contain_exactly(full_run)
        expect(described_class.single_step).to contain_exactly(single_run)
      end
    end

    describe "#single_step?" do
      it "is true with a target step" do
        expect(build(:orchestration_pipeline_run, pipeline:, target_step: step)).to be_single_step
      end

      it "is false without one" do
        expect(build(:orchestration_pipeline_run, pipeline:)).not_to be_single_step
      end
    end

    describe "#source_chain" do
      it "is just the run itself without a source" do
        run = create(:orchestration_pipeline_run, pipeline:)

        expect(run.source_chain).to eq([ run ])
      end

      it "lists the sources from the oldest to the run itself" do
        first = create(:orchestration_pipeline_run, pipeline:, status: "completed")
        second = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step, source_run: first)
        third = create(:orchestration_pipeline_run, pipeline:, target_step: step, source_run: second)

        expect(third.source_chain).to eq([ first, second, third ])
      end
    end

    describe "#deletable?" do
      it "is true for a failed full run" do
        expect(build(:orchestration_pipeline_run, status: "failed")).to be_deletable
      end

      it "is true for a single-step run, even a completed one" do
        expect(build(:orchestration_pipeline_run, status: "completed", target_step: step)).to be_deletable
      end

      it "is false for a completed full run" do
        expect(build(:orchestration_pipeline_run, status: "completed")).not_to be_deletable
      end

      it "is false for a run in progress" do
        run = build(:orchestration_pipeline_run, status: "running", started_at: 1.minute.ago, heartbeat_at: 1.minute.ago,
                                                 target_step: step)

        expect(run).not_to be_deletable
      end
    end

    describe "destroying a source run" do
      it "keeps the runs that pointed to it, without a source" do
        source = create(:orchestration_pipeline_run, pipeline:, status: "failed")
        run = create(:orchestration_pipeline_run, pipeline:, target_step: step, source_run: source)

        source.destroy!

        expect(run.reload.source_run).to be_nil
      end
    end
  end

  describe 'abandoned runs (GH #184)' do
    let(:now) { Time.zone.local(2026, 4, 1, 12) }

    before { travel_to now }

    it 'abandons a run only after more than twice the staleness window, with margin for clock and scheduler lag' do
      window = (described_class::STALE_AFTER + 1.minute) * 2 * 1.15

      expect(described_class::ABANDONED_AFTER).to be > window
    end

    it 'has an error message that names the idle window' do
      expect(described_class::ABANDONED_ERROR).to include(described_class::ABANDONED_AFTER.inspect)
    end

    describe '.abandoned' do
      let(:idle) { described_class::ABANDONED_AFTER + 1.minute }

      it 'includes an active run whose heartbeat is older than ABANDONED_AFTER' do
        run = create(:orchestration_pipeline_run, status: 'running', started_at: 3.hours.ago, heartbeat_at: idle.ago)

        expect(described_class.abandoned).to include(run)
      end

      it 'falls back to started_at when there is no heartbeat' do
        run = create(:orchestration_pipeline_run, status: 'running', started_at: idle.ago, heartbeat_at: nil)

        expect(described_class.abandoned).to include(run)
      end

      it 'falls back to created_at, so a pending run that never started is included' do
        run = create(:orchestration_pipeline_run, status: 'pending', created_at: idle.ago)

        expect(described_class.abandoned).to include(run)
      end

      it 'excludes runs idle for only 5 or 30 minutes (stale runs still resume on their own)' do
        five = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 5.minutes.ago)
        thirty = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 30.minutes.ago)

        expect(described_class.abandoned).not_to include(five, thirty)
      end

      it 'excludes completed and failed runs' do
        completed = create(:orchestration_pipeline_run, status: 'completed', created_at: 1.day.ago)
        failed = create(:orchestration_pipeline_run, status: 'failed', created_at: 1.day.ago)

        expect(described_class.abandoned).not_to include(completed, failed)
      end

      it 'excludes a run idle for exactly ABANDONED_AFTER and includes it one second later' do
        run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: described_class::ABANDONED_AFTER.ago)

        expect(described_class.abandoned).not_to include(run)

        travel 1.second

        expect(described_class.abandoned).to include(run)
      end

      it 'takes a custom threshold' do
        run = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 20.minutes.ago)

        expect(described_class.abandoned(15.minutes)).to include(run)
        expect(described_class.abandoned(25.minutes)).not_to include(run)
      end
    end

    describe '.fail_abandoned' do
      let(:idle) { described_class::ABANDONED_AFTER + 1.minute }
      let!(:run) do
        create(:orchestration_pipeline_run, status: 'running', claim_token: 'tok', started_at: 3.hours.ago, heartbeat_at: idle.ago)
      end

      def action_run(run, status) = create(:orchestration_action_run, pipeline_run: run, status:)

      it 'fails the run, releases its claim, records the error and finishes it at its last sign of life' do
        described_class.fail_abandoned(error: 'lost')

        expect(run.reload).to have_attributes(status: 'failed', claim_token: nil, error: 'lost', finished_at: run.heartbeat_at)
      end

      it 'finishes a run that never sent a heartbeat at its start, and one that never started at its creation' do
        started = create(:orchestration_pipeline_run, status: 'running', started_at: idle.ago, heartbeat_at: nil)
        queued = create(:orchestration_pipeline_run, status: 'pending', created_at: idle.ago - 1.hour)

        described_class.fail_abandoned

        expect(started.reload.finished_at).to eq(started.started_at)
        expect(queued.reload).to have_attributes(status: 'failed', finished_at: queued.created_at)
      end

      it 'defaults the error to ABANDONED_ERROR' do
        described_class.fail_abandoned

        expect(run.reload.error).to eq(described_class::ABANDONED_ERROR)
      end

      it 'returns the number of runs it failed' do
        create(:orchestration_pipeline_run, status: 'pending', created_at: idle.ago)
        create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)

        expect(described_class.fail_abandoned).to eq(2)
      end

      it 'returns 0 and changes nothing when no run is abandoned' do
        fresh = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)

        expect(described_class.fail_abandoned(older_than: 1.week)).to eq(0)
        expect(fresh.reload.status).to eq('running')
      end

      it 'fails the active action runs of the swept runs at the sweep time and keeps their other action runs' do
        pending = action_run(run, 'pending')
        running = action_run(run, 'running')
        completed = action_run(run, 'completed')
        failed = create(:orchestration_action_run, pipeline_run: run, status: 'failed', error: 'earlier', finished_at: 1.day.ago)

        described_class.fail_abandoned(error: 'lost')

        expect(Orchestration::ActionRun.where(id: [ pending.id, running.id ])).to all(have_attributes(status: 'failed', error: 'lost', finished_at: now))
        expect(completed.reload.status).to eq('completed')
        expect(failed.reload).to have_attributes(status: 'failed', error: 'earlier')
      end

      it 'leaves other runs and their action runs alone' do
        fresh = create(:orchestration_pipeline_run, status: 'running', heartbeat_at: 1.minute.ago)
        done = create(:orchestration_pipeline_run, status: 'completed', created_at: 1.day.ago)
        fresh_action = action_run(fresh, 'running')
        done_action = action_run(done, 'running')

        described_class.fail_abandoned

        expect(described_class.where(id: [ fresh.id, done.id ]).order(:id).pluck(:status)).to eq(%w[running completed])
        expect(Orchestration::ActionRun.where(id: [ fresh_action.id, done_action.id ]).pluck(:status)).to eq(%w[running running])
      end

      it 'leaves the swept run resumable' do
        described_class.fail_abandoned

        expect(run.reload).to be_resumable
      end

      it 'is seen by a read repeated inside the query cache' do
        ActiveRecord::Base.cache do
          expect(described_class.where(id: run.id).pick(:status)).to eq('running')

          described_class.fail_abandoned

          expect(described_class.where(id: run.id).pick(:status)).to eq('failed')
        end
      end

      it 'takes the same number of queries however many runs it sweeps' do # rubocop:disable RSpec/ExampleLength
        count_queries = lambda do
          queries = []
          counter = ->(*, payload) { queries << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
          ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { described_class.fail_abandoned }
          queries.size
        end
        create(:orchestration_pipeline_run, status: 'running', heartbeat_at: idle.ago)
        few = count_queries.call
        create_list(:orchestration_pipeline_run, 5, status: 'running', heartbeat_at: idle.ago).each { |r| action_run(r, 'running') }
        many = count_queries.call

        expect(many).to eq(few)
      end
    end
  end
end

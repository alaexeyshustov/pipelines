require 'rails_helper'

RSpec.describe Orchestration::Pipeline do
  it { expect(described_class.table_name).to eq("orchestration_pipelines") }

  describe 'validations' do
    it 'is valid with required attributes' do
      pipeline = build(:orchestration_pipeline)
      expect(pipeline).to be_valid
    end

    it_behaves_like 'requires attribute', :name, :orchestration_pipeline

    it 'defaults enabled to true' do
      pipeline = described_class.new(name: 'My Pipeline')
      expect(pipeline.enabled).to be true
    end

    it 'is valid with a blank cron_expression' do
      pipeline = build(:orchestration_pipeline, cron_expression: '')
      expect(pipeline).to be_valid
    end

    it 'is valid with a valid cron_expression' do
      pipeline = build(:orchestration_pipeline, cron_expression: '0 * * * *')
      expect(pipeline).to be_valid
    end

    it 'is invalid with a malformed cron_expression' do
      pipeline = build(:orchestration_pipeline, cron_expression: 'not-a-cron')
      expect(pipeline).not_to be_valid
      expect(pipeline.errors[:cron_expression]).to be_present
    end
  end

  describe '#first_enabled_step?' do
    let(:pipeline) { create(:orchestration_pipeline) }

    it 'is true for the first enabled step and false for a later one' do
      first = create(:orchestration_step, pipeline: pipeline, position: 1)
      second = create(:orchestration_step, pipeline: pipeline, position: 2)

      expect([ pipeline.first_enabled_step?(first), pipeline.first_enabled_step?(second) ]).to eq([ true, false ])
    end

    it 'skips a disabled first step' do
      disabled = create(:orchestration_step, pipeline: pipeline, position: 1, enabled: false)
      enabled = create(:orchestration_step, pipeline: pipeline, position: 2)

      expect([ pipeline.first_enabled_step?(disabled), pipeline.first_enabled_step?(enabled) ]).to eq([ false, true ])
    end

    it 'is false when the pipeline has no enabled step' do
      step = create(:orchestration_step, pipeline: pipeline, position: 1, enabled: false)

      expect(pipeline.first_enabled_step?(step)).to be(false)
    end
  end

  describe '#asks_initial_input?' do
    let(:schema) { { 'type' => 'object', 'properties' => { 'date' => { 'type' => 'string' } } } }
    let(:pipeline) { create(:orchestration_pipeline, initial_input_schema: schema) }
    let!(:first) { create(:orchestration_step, pipeline: pipeline, position: 1) }
    let!(:second) { create(:orchestration_step, pipeline: pipeline, position: 2) }

    it 'is false without a schema, with or without a step' do
      bare = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: bare, position: 1)

      expect([ bare.asks_initial_input?, bare.asks_initial_input?(step) ]).to eq([ false, false ])
    end

    it 'is true for a schema and no step (a full run)' do
      expect(pipeline.asks_initial_input?).to be(true)
    end

    it 'is true for the first enabled step' do
      expect(pipeline.asks_initial_input?(first)).to be(true)
    end

    it 'is false for a later step' do
      expect(pipeline.asks_initial_input?(second)).to be(false)
    end

    it 'follows the first enabled step when the first one is disabled' do
      first.update!(enabled: false)

      expect([ pipeline.asks_initial_input?(first), pipeline.asks_initial_input?(second) ]).to eq([ false, true ])
    end
  end

  describe 'associations' do
    it 'destroys steps when pipeline is destroyed' do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_step, pipeline: pipeline)
      expect { pipeline.destroy }.to change(Orchestration::Step, :count).by(-1)
    end

    it 'destroys pipeline_runs when pipeline is destroyed' do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline)
      expect { pipeline.destroy }.to change(Orchestration::PipelineRun, :count).by(-1)
    end
  end

  describe 'model field' do
    it 'defaults model to nil' do
      pipeline = described_class.new(name: 'My Pipeline')
      expect(pipeline.model).to be_nil
    end
  end

  describe '#next_run_at' do
    it 'returns nil when cron_expression is nil' do
      pipeline = build(:orchestration_pipeline, cron_expression: nil)
      expect(pipeline.next_run_at).to be_nil
    end

    it 'returns nil when cron_expression is blank' do
      pipeline = build(:orchestration_pipeline, cron_expression: '')
      expect(pipeline.next_run_at).to be_nil
    end

    it 'returns the next scheduled time from the given reference time' do
      pipeline = build(:orchestration_pipeline, cron_expression: '0 * * * *')
      from = Time.utc(2026, 3, 30, 10, 0, 0)
      result = pipeline.next_run_at(from: from)
      expect(result).to eq(Time.utc(2026, 3, 30, 11, 0, 0))
    end

    it 'defaults from to Time.current when not provided' do
      pipeline = build(:orchestration_pipeline, cron_expression: '0 * * * *')
      result = pipeline.next_run_at
      expect(result).to be_a(Time)
      expect(result).to be > Time.current
    end
  end

  describe "#latest_run" do
    it "returns the most recently created run" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, created_at: 2.days.ago)
      newest = create(:orchestration_pipeline_run, pipeline: pipeline, created_at: 1.hour.ago)
      expect(pipeline.latest_run).to eq(newest)
    end

    it "returns nil when the pipeline has no runs" do
      pipeline = create(:orchestration_pipeline)
      expect(pipeline.latest_run).to be_nil
    end
  end

  describe "#run_in_progress?" do
    it "is true when a pending run exists" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending")
      expect(pipeline.run_in_progress?).to be true
    end

    it "is true when a running run exists" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "running")
      expect(pipeline.run_in_progress?).to be true
    end

    it "is false when only completed or failed runs exist" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "completed")
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "failed")
      expect(pipeline.run_in_progress?).to be false
    end

    it "is false when the pipeline has no runs" do
      pipeline = create(:orchestration_pipeline)
      expect(pipeline.run_in_progress?).to be false
    end

    it "is true for a running run with a recent heartbeat" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 1.hour.ago, heartbeat_at: 1.minute.ago)
      expect(pipeline.run_in_progress?).to be true
    end

    it "is false for a running run whose heartbeat is stale (its job died)" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 1.hour.ago, heartbeat_at: 15.minutes.ago)
      expect(pipeline.run_in_progress?).to be false
    end

    it "falls back to started_at, then created_at, when there is no heartbeat" do
      pipeline = create(:orchestration_pipeline)
      create(:orchestration_pipeline_run, pipeline: pipeline, status: "running", started_at: 15.minutes.ago, created_at: 1.minute.ago)
      expect(pipeline.run_in_progress?).to be false

      create(:orchestration_pipeline_run, pipeline: pipeline, status: "pending", created_at: 1.minute.ago)
      expect(pipeline.run_in_progress?).to be true
    end
  end

  describe "#enabled_steps" do
    it "returns only enabled steps ordered by position" do
      pipeline = create(:orchestration_pipeline)
      step2 = create(:orchestration_step, pipeline: pipeline, position: 2, enabled: true)
      create(:orchestration_step, pipeline: pipeline, position: 3, enabled: false)
      step1 = create(:orchestration_step, pipeline: pipeline, position: 1, enabled: true)
      expect(pipeline.enabled_steps.to_a).to eq([ step1, step2 ])
    end
  end

  describe "#steps_with_actions" do
    it "returns the pipeline steps ordered by position" do
      pipeline = create(:orchestration_pipeline)
      step2 = create(:orchestration_step, pipeline: pipeline, position: 2)
      step1 = create(:orchestration_step, pipeline: pipeline, position: 1)
      expect(pipeline.steps_with_actions.to_a).to eq([ step1, step2 ])
    end

    it "eager loads each step's step_actions" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline: pipeline)
      action = create(:orchestration_action, kind: :agent)
      create(:orchestration_step_action, step: step, action: action, position: 1)
      loaded_step = pipeline.steps_with_actions.to_a.first
      expect(loaded_step.step_actions).to be_loaded
    end
  end

  describe ".with_step_counts" do
    before do
      create(:orchestration_pipeline, name: "Alpha")
      pipeline_b = create(:orchestration_pipeline, name: "Bravo")
      pipeline_c = create(:orchestration_pipeline, name: "Charlie")
      create_list(:orchestration_step, 3, pipeline: pipeline_c)
      create(:orchestration_step, pipeline: pipeline_b)
    end

    it "returns the exact step_count per pipeline" do
      counts = described_class.with_step_counts.to_h { |p| [ p.name, p.step_count.to_i ] }
      expect(counts).to eq("Alpha" => 0, "Bravo" => 1, "Charlie" => 3)
    end

    it "orders pipelines by name" do
      expect(described_class.with_step_counts.map(&:name)).to eq(%w[Alpha Bravo Charlie])
    end
  end

  # GH #179: which steps can start on their own.
  describe "#startable_step_ids and #startable_step?" do
    let(:pipeline) { create(:orchestration_pipeline) }
    let!(:first_step) { create(:orchestration_step, pipeline:, position: 1) }
    let!(:second_step) { create(:orchestration_step, pipeline:, position: 2) }
    let!(:third_step) { create(:orchestration_step, pipeline:, position: 3) }
    let!(:fourth_step) { create(:orchestration_step, pipeline:, position: 4) }
    let(:step_actions) do
      [ first_step, second_step, third_step, fourth_step ].index_with { |s| create(:orchestration_step_action, step: s, position: 1) }
    end

    def record(run, step, status)
      create(:orchestration_action_run, pipeline_run: run, step_action: step_actions.fetch(step), status:)
    end

    it "offers only the first step when there are no runs" do
      expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id)
    end

    it "offers the steps up to the one a failed full run stopped at" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed")
      record(run, first_step, "completed")
      record(run, second_step, "completed")
      record(run, third_step, "failed")

      expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id, second_step.id, third_step.id)
    end

    it "offers every step after a completed full run" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed")
      [ first_step, second_step, third_step, fourth_step ].each { |s| record(run, s, "completed") }

      expect(pipeline.startable_step_ids.to_a).to match_array([ first_step, second_step, third_step, fourth_step ].map(&:id))
    end

    it "keeps the earlier outputs reachable through a single-step run's source chain" do
      full = create(:orchestration_pipeline_run, pipeline:, status: "failed", created_at: 2.hours.ago)
      record(full, first_step, "completed")
      record(full, second_step, "failed")
      single = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: second_step, source_run: full)
      record(single, second_step, "completed")

      expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id, second_step.id, third_step.id)
    end

    it "is reset by a new run of the first step" do
      full = create(:orchestration_pipeline_run, pipeline:, status: "failed", created_at: 2.hours.ago)
      record(full, first_step, "completed")
      record(full, second_step, "completed")
      record(full, third_step, "failed")
      restart = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: first_step)
      record(restart, first_step, "completed")

      expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id, second_step.id)
    end

    it "does not count a step with an unfinished step action as done" do
      second_action = create(:orchestration_step_action, step: first_step, position: 2)
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed")
      record(run, first_step, "completed")
      create(:orchestration_action_run, pipeline_run: run, step_action: second_action, status: "failed")

      expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id)
    end

    it "skips a disabled previous step" do
      second_step.update!(enabled: false)
      run = create(:orchestration_pipeline_run, pipeline:, status: "failed")
      record(run, first_step, "completed")

      expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id, third_step.id)
    end

    it "treats the first enabled step as the one that can always start" do
      first_step.update!(enabled: false)

      expect(pipeline.startable_step_ids.to_a).to contain_exactly(second_step.id)
    end

    context "when a step has no step actions" do
      let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "failed") }
      let(:first_action) { create(:orchestration_step_action, step: first_step, position: 1) }
      let(:third_action) { create(:orchestration_step_action, step: third_step, position: 1) }

      it "does not let an empty step bridge a failed step" do
        create(:orchestration_action_run, pipeline_run: run, step_action: first_action, status: "failed")
        third_action

        expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id)
      end

      it "lets an empty step pass through a completed step" do
        create(:orchestration_action_run, pipeline_run: run, step_action: first_action, status: "completed")
        third_action

        expect(pipeline.startable_step_ids.to_a).to contain_exactly(first_step.id, second_step.id, third_step.id)
      end
    end

    it "answers for one step with #startable_step?" do
      expect(pipeline.startable_step?(first_step)).to be(true)
      expect(pipeline.startable_step?(second_step)).to be(false)
    end
  end

  describe "destroying a pipeline with single-step runs" do
    it "removes the runs and the steps they target" do
      pipeline = create(:orchestration_pipeline)
      step = create(:orchestration_step, pipeline:, position: 1)
      create(:orchestration_pipeline_run, pipeline:, target_step: step)

      expect { pipeline.destroy! }.to change(Orchestration::PipelineRun, :count).by(-1)
                                  .and change(Orchestration::Step, :count).by(-1)
    end
  end
end

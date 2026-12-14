require "rails_helper"

# GH #185. The collaborator extracted from PipelineRunner. Assumed interface (the design fixes the name and the
# file, not the signature): StepActionRuns.new(pipeline_run) and #prepare(step) -> the step's ActionRuns, one per
# step action in position order: completed rows kept, other rows reset in place, missing rows created pending.
RSpec.describe Orchestration::StepActionRuns do
  let(:pipeline) { create(:orchestration_pipeline) }
  let(:pipeline_run) { create(:orchestration_pipeline_run, pipeline:, status: "running") }
  let(:step) { create(:orchestration_step, pipeline:, position: 1) }
  let(:step_action_a) { create(:orchestration_step_action, step:, position: 1) }
  let(:step_action_b) { create(:orchestration_step_action, step:, position: 2) }

  def prepared(target_step = step)
    described_class.new(pipeline_run).prepare(Orchestration::Step.includes(:step_actions).find(target_step.id))
  end

  describe "#prepare" do
    it "creates a pending ActionRun with an empty input for a step action that has none" do
      step_action_a

      result = prepared

      expect(result).to contain_exactly(have_attributes(step_action_id: step_action_a.id, status: "pending", input: {}))
      expect(Orchestration::ActionRun.where(pipeline_run:).count).to eq(1)
    end

    it "keeps a completed ActionRun exactly as it is" do
      done = create(:orchestration_action_run, pipeline_run:, step_action: step_action_a, status: "completed",
                                               input: { "x" => 1 }, output: { "y" => 2 },
                                               started_at: 2.hours.ago, finished_at: 1.hour.ago)
      snapshot = done.reload.attributes.except("updated_at")

      result = prepared

      expect(result.map(&:id)).to eq([ done.id ])
      expect(done.reload.attributes.except("updated_at")).to eq(snapshot)
    end

    it "resets a failed ActionRun in place" do # rubocop:disable RSpec/ExampleLength
      failed = create(:orchestration_action_run, pipeline_run:, step_action: step_action_a, status: "failed",
                                                 input: { "x" => 1 }, output: { "y" => 2 }, error: "boom",
                                                 error_details: { "category" => "c" }, chat_id: create(:chat).id,
                                                 agent_snapshot: { "model" => "m" },
                                                 started_at: 2.hours.ago, finished_at: 1.hour.ago)

      result = prepared

      expect(result.map(&:id)).to eq([ failed.id ])
      expect(failed.reload).to have_attributes(
        status: "pending", input: {}, output: nil, error: nil, error_details: nil,
        chat_id: nil, agent_snapshot: nil, started_at: nil, finished_at: nil
      )
    end

    it "resets a running ActionRun left by a dead worker in place" do
      running = create(:orchestration_action_run, pipeline_run:, step_action: step_action_a, status: "running",
                                                  started_at: 1.hour.ago)

      prepared

      expect(running.reload).to have_attributes(status: "pending", started_at: nil)
      expect(Orchestration::ActionRun.where(pipeline_run:).count).to eq(1)
    end

    it "handles a mix of completed, failed and missing rows, returning them in step action order" do
      done = create(:orchestration_action_run, pipeline_run:, step_action: step_action_a, status: "completed")
      step_action_b

      result = prepared

      expect(result.map(&:step_action_id)).to eq([ step_action_a.id, step_action_b.id ])
      expect(result.first.id).to eq(done.id)
      expect(result.last).to have_attributes(status: "pending")
    end

    it "does not touch the ActionRuns of another pipeline run" do
      step_action_a
      other = create(:orchestration_action_run, step_action: step_action_a, status: "failed", error: "theirs")

      prepared

      expect(other.reload).to have_attributes(status: "failed", error: "theirs")
    end

    it "is idempotent: preparing twice leaves one row per step action" do
      step_action_a
      step_action_b
      collaborator = described_class.new(pipeline_run)
      loaded = Orchestration::Step.includes(:step_actions).find(step.id)

      collaborator.prepare(loaded)
      collaborator.prepare(loaded)

      expect(Orchestration::ActionRun.where(pipeline_run:).group(:step_action_id).count.values).to eq([ 1, 1 ])
    end

    it "loads the run's ActionRuns once however many steps are prepared" do # rubocop:disable RSpec/ExampleLength
      steps = Array.new(3) { |i| create(:orchestration_step, pipeline:, position: i + 2) }
      steps.each do |s|
        sa = create(:orchestration_step_action, step: s)
        create(:orchestration_action_run, pipeline_run:, step_action: sa, status: "completed")
      end
      loaded = Orchestration::Step.includes(:step_actions).where(id: steps.map(&:id)).order(:position).to_a
      collaborator = described_class.new(pipeline_run)
      selects = 0
      counter = lambda do |*, payload|
        selects += 1 if payload[:sql].match?(/\ASELECT .*FROM "orchestration_action_runs"/) && payload[:name] != "SCHEMA"
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { loaded.each { |s| collaborator.prepare(s) } }

      expect(selects).to eq(1)
    end
  end
end

require "rails_helper"

RSpec.describe Orchestration::PipelineRepository do
  let(:pipeline) { create(:orchestration_pipeline, name: "Ingest") }

  describe ".enabled_steps" do
    it "returns the enabled steps in position order with their step actions, actions and agents loaded" do
      second = create(:orchestration_step, pipeline:, position: 2)
      first = create(:orchestration_step, pipeline:, position: 1)
      create(:orchestration_step, pipeline:, position: 3, enabled: false)
      create(:orchestration_step_action, step: first)

      steps = described_class.enabled_steps(pipeline)

      expect(steps).to eq([ first, second ])
      step_action = steps.first.step_actions.first
      expect([ steps.first.association(:step_actions), step_action.association(:action), step_action.action.association(:agent) ])
        .to all(be_loaded)
    end
  end

  describe ".name_taken?" do
    before { pipeline }

    it("is true for a pipeline's name") { expect(described_class.name_taken?("Ingest")).to be(true) }
    it("is false for a free name") { expect(described_class.name_taken?("Other")).to be(false) }
  end

  describe ".preload_for_export" do
    it "loads the steps, step actions, actions and agents" do
      create(:orchestration_step_action, step: create(:orchestration_step, pipeline:))
      loaded = Orchestration::Pipeline.find(pipeline.id)

      described_class.preload_for_export([ loaded ])

      step_action = loaded.steps.first.step_actions.first
      expect([ loaded.association(:steps), loaded.steps.first.association(:step_actions), step_action.association(:action),
               step_action.action.association(:agent) ]).to all(be_loaded)
    end
  end
end

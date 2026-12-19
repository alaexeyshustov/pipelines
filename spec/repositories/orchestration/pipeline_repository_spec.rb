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

  describe ".matching" do
    it "finds a pipeline by id" do
      expect(described_class.matching(pipeline.id.to_s)).to eq([ pipeline ])
    end

    it "finds a pipeline by name" do
      pipeline

      expect(described_class.matching("Ingest")).to eq([ pipeline ])
    end

    it "looks an all-digit value up as an id first" do
      by_id = create(:orchestration_pipeline, name: "Other")
      create(:orchestration_pipeline, name: by_id.id.to_s)

      expect(described_class.matching(by_id.id.to_s)).to eq([ by_id ])
    end

    it "falls back to the name for an all-digit value that is no id" do
      named = create(:orchestration_pipeline, name: "9999999")

      expect(described_class.matching("9999999")).to eq([ named ])
    end

    it "treats a value that is not all digits as a name only" do
      expect(described_class.matching("#{pipeline.id} ")).to be_empty
    end

    it "returns every pipeline that shares the name" do
      first = create(:orchestration_pipeline, name: "Twin")
      second = create(:orchestration_pipeline, name: "Twin")

      expect(described_class.matching("Twin")).to contain_exactly(first, second)
    end

    it "returns an empty array when nothing matches" do
      expect(described_class.matching("Nope")).to eq([])
    end
  end

  describe ".matching_steps" do
    let!(:step) { create(:orchestration_step, pipeline:, name: "extract", position: 1) }

    it "finds a step by id or by name" do
      expect([ described_class.matching_steps(pipeline, step.id.to_s), described_class.matching_steps(pipeline, "extract") ])
        .to eq([ [ step ], [ step ] ])
    end

    it "is scoped to the pipeline" do
      other = create(:orchestration_step, pipeline: create(:orchestration_pipeline), name: "extract", position: 1)

      expect(described_class.matching_steps(pipeline, other.id.to_s)).to be_empty
      expect(described_class.matching_steps(pipeline, "extract")).to eq([ step ])
    end

    it "returns every step that shares the name" do
      twin = create(:orchestration_step, pipeline:, name: "extract", position: 2)

      expect(described_class.matching_steps(pipeline, "extract")).to contain_exactly(step, twin)
    end

    it "returns an empty array when nothing matches" do
      expect(described_class.matching_steps(pipeline, "nope")).to eq([])
    end
  end
end

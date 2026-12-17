require "rails_helper"

RSpec.describe Orchestration::StepsRunListComponent, type: :component do
  subject(:rendered) { render_inline(component) }

  let(:pipeline) { build_stubbed(:orchestration_pipeline, id: 1) }
  let(:step) { build_stubbed(:orchestration_step, id: 10, pipeline: pipeline, name: "Parse Emails", position: 1) }
  let(:action_runs_by_step) { {} }
  let(:run) { build_stubbed(:orchestration_pipeline_run, pipeline: pipeline, initial_input: nil) }

  let(:component) do
    described_class.new(pipeline: pipeline, run: run, action_runs_by_step: action_runs_by_step)
  end

  before do
    allow(pipeline).to receive(:steps).and_return([ step ])
  end

  it "renders a grid container" do
    expect(rendered.css("div.grid")).to be_present
  end

  it "renders a step run for each step" do
    expect(rendered.css("[data-testid='step-run']")).to be_present
  end

  it "renders the step name" do
    expect(rendered.text).to include("Parse Emails")
  end

  context "when action_runs exist for a step" do
    let(:action_run) do
      sa = build_stubbed(:orchestration_step_action, id: 1, step: step,
                         action: build_stubbed(:orchestration_action, name: "Classify Agent"),
                         output_key: "classification")
      build_stubbed(:orchestration_action_run, step_action: sa, status: "completed",
                    started_at: nil, finished_at: nil, error: nil, input: nil, output: nil)
    end
    let(:action_runs_by_step) { { step.id => [ action_run ] } }

    it "renders the action run" do
      expect(rendered.css("[data-testid='action-run']")).to be_present
    end
  end

  # GH #179
  describe "a single-step run" do
    subject(:rendered) { render_inline(described_class.new(pipeline:, run:, action_runs_by_step:)) }

    let(:pipeline) { create(:orchestration_pipeline) }
    let(:first_step) { create(:orchestration_step, pipeline:, position: 1, name: "Fetch") }
    let(:second_step) { create(:orchestration_step, pipeline:, position: 2, name: "Classify") }
    let(:first_action) { create(:orchestration_step_action, step: first_step, position: 1, output_key: "fetched") }
    let(:second_action) { create(:orchestration_step_action, step: second_step, position: 1, output_key: "classified") }
    let(:source) { create(:orchestration_pipeline_run, pipeline:, status: "completed") }
    let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: second_step, source_run: source) }
    let(:action_run) { create(:orchestration_action_run, pipeline_run: run, step_action: second_action, status: "completed", output: {}) }
    let(:action_runs_by_step) { { second_step.id => [ action_run ] } }

    before do
      allow(pipeline).to receive(:steps).and_call_original # the outer before stubs it with a single step
      create(:orchestration_action_run, pipeline_run: source, step_action: first_action, status: "completed",
                                        output: { "headline" => "from the source run" })
    end

    it "marks the other steps as not in this run" do
      first = rendered.css("[data-testid='step-run']").first

      expect(first.text).to include("Fetch", "not in this run")
    end

    it "does not mark the target step" do
      expect(rendered.css("[data-testid='step-run']").last.text).not_to include("not in this run")
    end

    it "offers the outputs of the source chain as available outputs" do
      expect(rendered.css("[data-testid='step-run']").last.text).to include("fetched", "from the source run")
    end
  end
end

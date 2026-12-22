require "rails_helper"

RSpec.describe Orchestration::StepRunComponent, type: :component do
  subject(:rendered) { render_inline(component) }

  let(:pipeline) { build_stubbed(:orchestration_pipeline, id: 1) }
  let(:step) { build_stubbed(:orchestration_step, id: 10, pipeline: pipeline, name: "Parse Emails", position: 1) }
  let(:entry) { { step: step, action_runs: [], derived_status: "pending" } }
  let(:component) { described_class.new(entry: entry) }

  it "renders the step run wrapper" do
    expect(rendered.css("[data-testid='step-run']")).to be_present
  end

  it "renders the step position" do
    expect(rendered.css("[data-testid='step-position']").text.strip).to eq("1")
  end

  it "renders the step name" do
    expect(rendered.css("[data-testid='step-name']").text.strip).to eq("Parse Emails")
  end

  it "renders the derived status badge" do
    expect(rendered.text).to include("Pending")
  end

  it "renders the empty message when there are no action runs" do
    expect(rendered.css("[data-testid='no-action-runs']")).to be_present
    expect(rendered.text).to include("No action runs recorded for this step.")
  end

  context "when action_runs are present" do
    let(:action_run) do
      step_action = build_stubbed(:orchestration_step_action,
                                  action: build_stubbed(:orchestration_action, name: "Classify Agent"))
      build_stubbed(:orchestration_action_run,
                    step_action: step_action,
                    status: "completed",
                    started_at: nil,
                    finished_at: nil,
                    error: nil,
                    input: nil,
                    output: nil)
    end
    let(:entry) { { step: step, action_runs: [ action_run ], derived_status: "completed" } }

    it "does not render the empty message" do
      expect(rendered.css("[data-testid='no-action-runs']")).to be_empty
    end

    it "renders the action run" do
      expect(rendered.css("[data-testid='action-run']")).to be_present
    end

    it "renders the action name within the action run" do
      expect(rendered.text).to include("Classify Agent")
    end
  end

  context "when derived_status is failed" do
    let(:entry) { { step: step, action_runs: [], derived_status: "failed" } }

    it "renders the failed status badge" do
      expect(rendered.text).to include("Failed")
    end
  end

  # GH #269: the cost of the step; StepsRunListComponent adds usage: to the entry.
  describe "usage" do
    let(:pipeline) { create(:orchestration_pipeline) }
    let(:step) { create(:orchestration_step, pipeline:, name: "Parse Emails", position: 1) }
    let(:run) { create(:orchestration_pipeline_run, pipeline:, status: "completed") }
    let(:entry) { { step:, action_runs: [], derived_status: "completed", usage: } }
    let(:usage) { Orchestration::PipelineRunUsageQuery.call(run_ids: [ run.id ]).by_step[[ run.id, "step-#{step.id}" ]] }

    context "when the step has usage" do
      before do
        2.times do
          RubyLLM::ActiveRecord::Usage.create!(operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded",
                                               input_tokens: 100, output_tokens: 50, total_cost: 0.0123,
                                               workflow_id: "pipeline-run-#{run.id}", workflow_step_id: "step-#{step.id}")
        end
      end

      it "shows the step cost, summed over its parallel actions" do
        expect(rendered.css("[data-testid='step-cost']").text).to include("$0.0246")
      end

      it "labels the cost for assistive technology" do
        cost = rendered.css("[data-testid='step-cost']")
        label = [ cost.text, cost.attr("aria-label")&.value, cost.css("*").pluck("aria-label") ].flatten.join(" ")

        expect(label).to match(/\bCost\b/i)
      end
    end

    context "when the step has no usage" do
      it "shows a placeholder" do
        expect(rendered.css("[data-testid='step-cost']").text.strip).to eq("—")
      end
    end

    context "when the entry carries no usage at all" do
      let(:entry) { { step:, action_runs: [], derived_status: "pending" } }

      it "shows no cost" do
        expect(rendered.css("[data-testid='step-cost']")).to be_empty
      end
    end
  end
end

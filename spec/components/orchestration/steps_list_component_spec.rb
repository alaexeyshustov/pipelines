require "rails_helper"

RSpec.describe Orchestration::StepsListComponent, type: :component do
  subject(:rendered) { render_inline(described_class.new(pipeline:, steps: pipeline.steps_with_actions.to_a, actions: Orchestration::Action.all.to_a)) }

  let(:pipeline) { create(:orchestration_pipeline) }
  let(:list_step) { create(:orchestration_step, pipeline:, position: 1, name: "Classify emails") }
  let(:embed_step) { create(:orchestration_step, pipeline:, position: 2, name: "Embed emails") }
  let(:classify) { create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsClassify") }
  let(:embed) { create(:orchestration_action, :service_kind, agent_class: "Orchestration::Executors::EmailsEmbed") }
  let(:mapped_path) { "tagged" }

  before do
    create(:orchestration_step_action, step: list_step, position: 1, output_key: "classify_emails", action: classify,
                                       input_mapping: { "email_ids" => { "value" => [] } })
    create(:orchestration_step_action, step: embed_step, position: 1, output_key: "embed_emails", action: embed,
                                       input_mapping: { "email_ids" => { "from" => "classify_emails", "path" => mapped_path } })
  end

  it "offers the paths of a service step's output_schema to the steps after it" do
    options = rendered.css("select[data-testid='path-select'] option").pluck("value")

    expect(options).to include("tagged", "untagged", "failed")
  end

  it "offers the service step's output key as a from option" do
    expect(rendered.css("select[data-testid='from-select'] option[value='classify_emails']")).to be_present
  end

  it "shows no validation error for a path that exists in the service output" do
    expect(rendered.css("[data-testid='validity-badge']").map { |badge| badge.text.strip }).to all(eq("Valid"))
  end

  context "when the mapped path is not in the service output schema" do
    let(:mapped_path) { "nonexistent" }

    it "marks the step as having an error" do
      badges = rendered.css("[data-testid='validity-badge']").map { |badge| badge.text.strip }

      expect(badges).to include("1 error")
    end
  end

  # GH #179
  describe "Run this step buttons" do
    let(:buttons) { rendered.css("button").select { |b| b.text.include?("Run this step") } }

    it "enables only the steps that can start", :aggregate_failures do
      expect(buttons.size).to eq(2)
      expect(buttons.first["disabled"]).to be_nil
      expect(buttons.last["disabled"]).to be_present
    end

    it "enables the next step once the previous one completed" do
      run = create(:orchestration_pipeline_run, pipeline:, status: "completed")
      create(:orchestration_action_run, pipeline_run: run, step_action: list_step.step_actions.first, status: "completed", output: {})

      expect(buttons.pluck("disabled")).to all(be_nil)
    end

    it "disables every button while a run is in progress" do
      create(:orchestration_pipeline_run, pipeline:, status: "running", started_at: 1.minute.ago, heartbeat_at: 1.minute.ago)

      expect(buttons.pluck("disabled")).to all(be_present)
    end

    it "asks for the initial input on the first enabled step, not the first by position" do
      list_step.update!(enabled: false)
      pipeline.update!(initial_input_schema: { "type" => "object", "properties" => { "q" => { "type" => "string" } } })

      expect(rendered.css("dialog").map { |d| d.text }.join).to include(%(Run step "#{embed_step.name}"))
    end

    it "asks for the startable steps once, not per step" do
      allow(pipeline).to receive(:startable_step_ids).and_call_original

      render_inline(described_class.new(pipeline:, steps: pipeline.steps_with_actions.to_a, actions: []))

      expect(pipeline).to have_received(:startable_step_ids).once
    end
  end
end

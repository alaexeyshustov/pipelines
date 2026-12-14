require "rails_helper"

RSpec.describe Orchestration::StepRepository do
  let(:step) { create(:orchestration_step) }

  it ".output_keys lists the output keys of the step's actions" do
    create(:orchestration_step_action, step:, output_key: "emails")
    create(:orchestration_step_action, step:, output_key: "tags")
    create(:orchestration_step_action, output_key: "elsewhere")

    expect(described_class.output_keys(step)).to contain_exactly("emails", "tags")
  end

  it ".update_input_mapping stores the mapping" do
    step_action = create(:orchestration_step_action, step:)
    described_class.update_input_mapping(step_action, { "ids" => "emails.ids" })
    expect(step_action.reload.input_mapping).to eq("ids" => "emails.ids")
  end
end

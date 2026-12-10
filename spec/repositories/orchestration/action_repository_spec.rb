require "rails_helper"

RSpec.describe Orchestration::ActionRepository do
  let(:agent) { create(:orchestration_agent) }

  it ".first_for_agent returns the first agent action running the agent" do
    first = create(:orchestration_action, agent:)
    create(:orchestration_action, agent:)
    create(:orchestration_action)

    expect(described_class.first_for_agent(agent)).to eq(first)
  end

  it ".first_for_agent returns nil when no action runs the agent" do
    expect(described_class.first_for_agent(agent)).to be_nil
  end
end

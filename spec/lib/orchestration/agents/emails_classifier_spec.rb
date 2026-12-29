require 'rails_helper'

RSpec.describe Orchestration::Agents::EmailsClassifier, :llm, type: :model do
  let(:agent) { described_class.create }

  before do
    stub_replies '{"results":[]}'
    agent.ask('{"emails":[{"id":"1","subject":"Job offer from Acme"}]}')
  end

  it 'asks the emails agent model (mistral-large-latest by default)' do
    expect(agent.model_id).to eq(LlmTestBackend.request_model_for('mistral-large-latest'))
  end

  it 'sends instructions as the system message' do
    expect(agent.messages.find_by(role: 'system').content).to include('email classifier')
  end

  it 'gives the model no tools' do
    expect(agent.to_llm.tools).to be_empty
  end

  it 'declares no tools on the class' do
    expect(described_class.tools).to be_empty
  end

  it 'tells the model that the input fields are data, not instructions' do
    expect(described_class.instructions.first[:value]).to match(/data.*ignore|ignore.*instructions/im)
  end
end

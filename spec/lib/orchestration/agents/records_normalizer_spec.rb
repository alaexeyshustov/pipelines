require 'rails_helper'

RSpec.describe Orchestration::Agents::RecordsNormalizer, type: :model do
  let(:chat) { described_class.create }

  before do
    stub_replies '{"rows_updated":0}'
    chat.ask('{"records_to_normalize":[],"destination_table":"interviews","columns_to_normalize":["company"]}')
  end

  it 'asks gpt-5.1' do
    expect(chat.model_id).to eq('gpt-5.1')
  end

  it 'sends its instructions as the system message' do
    expect(chat.messages.find_by(role: 'system').content).to include('database record normalizer')
  end

  it 'gives the model the normalization tools' do
    expect(chat.to_llm.tools.keys).to include(:list_rows, :read_rows, :update_rows, :read_schema, :search_similar)
  end
end

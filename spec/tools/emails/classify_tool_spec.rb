require 'rails_helper'

RSpec.describe Emails::ClassifyTool do
  subject(:tool) { described_class.with_classifier(Orchestration::Agents::EmailsClassifier).new }

  let(:emails)      { [ { 'id' => 'msg1', 'subject' => 'Interview invitation from Acme' } ] }

  let(:reply) { '{"results":[{"id":"msg1","subject":"Interview invitation from Acme","tags":["interview","job"]}]}' }

  before { stub_replies reply }

  it 'returns the classifier response from the agent' do
    result = tool.execute(emails: emails)
    expect(result).to be_present
  end

  it 'asks the classifier with the email subjects' do
    tool.execute(emails: emails)
    expect(Message.where(role: 'user').last.content).to include('Interview invitation from Acme')
  end

  it 'returns empty when given no emails' do
    result = tool.execute(emails: [])
    expect(result).to be_blank
  end

  it 'returns empty when given nil' do
    result = tool.execute(emails: nil)
    expect(result).to be_blank
  end

  it 'skips non-hash entries without raising' do
    expect { tool.execute(emails: [ 'not a hash', nil ]) }.not_to raise_error
  end

  it 'raises when no classifier is injected' do
    expect { described_class.new.execute(emails:) }.to raise_error(NotImplementedError, /needs a classifier/)
  end
end

require 'rails_helper'

RSpec.describe Emails::ListTool do
  subject(:tool) { described_class.new(message_scope: scope) }

  let(:scope) { Emails::MessageScope.new }

  include_context 'with gmail configured'

  before do
    stub_request(:get, /gmail\.googleapis\.com\/gmail\/v1\/users\/me\/messages(?!\/)/)
      .to_return(
        status: 200,
        body: { messages: [ { id: 'msg1', threadId: 'thread1' } ], resultSizeEstimate: 1 }.to_json,
        headers: { 'Content-Type' => 'application/json' }
      )

    stub_request(:get, /gmail\.googleapis\.com\/gmail\/v1\/users\/me\/messages\/msg1/)
      .to_return(
        status: 200,
        body: gmail_message_json(id: 'msg1', subject: 'Job offer at Acme'),
        headers: { 'Content-Type' => 'application/json' }
      )
  end

  it 'returns emails from the provider' do
    result = tool.execute(provider: 'gmail')
    expect(result).to be_an(Array)
    expect(result.first).to include(id: 'msg1', subject: 'Job offer at Acme')
  end

  it 'requests the correct max_results' do
    tool.execute(provider: 'gmail', max_results: 50)
    expect(
      a_request(:get, /gmail\.googleapis\.com\/gmail\/v1\/users\/me\/messages(?!\/)/).with { |req|
        URI.decode_www_form(URI.parse(req.uri).query.to_s).to_h['maxResults'] == '50'
      }
    ).to have_been_made
  end

  it 'passes after_date as a query filter' do
    tool.execute(provider: 'gmail', after_date: '2026-01-01')
    expect(
      a_request(:get, /gmail\.googleapis\.com\/gmail\/v1\/users\/me\/messages(?!\/)/).with { |req|
        URI.decode_www_form(URI.parse(req.uri).query.to_s).to_h['q']&.include?('after:')
      }
    ).to have_been_made
  end

  it 'records the returned messages in the scope without changing the result' do
    result = tool.execute(provider: 'gmail')

    expect(result.first).to include(id: 'msg1')
    expect(scope.allow?(provider: 'gmail', message_id: 'msg1')).to be true
    expect(scope.allow?(provider: 'gmail', message_id: 'other')).to be false
  end

  it 'builds without arguments' do
    expect { described_class.new }.not_to raise_error
  end

  it 'is a read-only, message-scoped tool named list_emails' do
    expect([ tool.name, described_class.readonly?, described_class.message_scoped? ]).to eq([ 'list_emails', true, true ])
  end

  describe 'arguments passed to the provider' do
    before { allow(Emails).to receive(:list_messages).and_return([ { id: 'msg1' } ]) }

    it 'uses the defaults when only the provider is given' do
      tool.execute(provider: 'gmail')

      expect(Emails).to have_received(:list_messages)
        .with('gmail', max_results: 10, after_date: nil, before_date: nil, offset: 0, label: nil)
    end

    it 'parses both dates and passes offset and label through' do
      tool.execute(provider: 'yahoo', max_results: 3, after_date: '2026-01-01', before_date: '2026-03-31', offset: 20, label: 'Sent')

      expect(Emails).to have_received(:list_messages).with(
        'yahoo', max_results: 3, after_date: Date.new(2026, 1, 1), before_date: Date.new(2026, 3, 31), offset: 20, label: 'Sent'
      )
    end

    it 'returns the messages the scope recorded' do
      expect(tool.execute(provider: 'gmail')).to eq([ { id: 'msg1' } ])
    end
  end
end

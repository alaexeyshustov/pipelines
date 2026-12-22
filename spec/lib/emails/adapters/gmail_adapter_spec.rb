require 'rails_helper'

RSpec.describe Emails::Adapters::GmailAdapter do
  include GmailHelpers

  subject(:adapter) { described_class.from_env }

  let(:messages_url) { "#{GmailHelpers::GMAIL_BASE_URL}/messages" }

  before { setup_gmail }
  after  { teardown_gmail }

  describe '.setup' do
    it 'delegates to GmailSession.setup' do
      allow(Emails::Adapters::GmailSession).to receive(:setup)

      described_class.setup

      expect(Emails::Adapters::GmailSession).to have_received(:setup)
    end
  end

  describe '#list_messages' do
    it 'returns messages with subject, from, and id',
       vcr: { cassette_name: 'emails/adapters/gmail/list_messages',
              record: :none, match_requests_on: %i[method path] } do
      messages = adapter.list_messages(max_results: 1)

      expect(messages).to be_an(Array)
      expect(messages.first).to include(
        id:      'msg1',
        subject: 'Job Application Update',
        from:    'hr@company.com'
      )
    end

    it 'applies after_date and before_date as query filters',
       vcr: { cassette_name: 'emails/adapters/gmail/list_messages',
              record: :none, match_requests_on: %i[method path] } do
      messages = adapter.list_messages(
        max_results:  1,
        after_date:   Date.new(2026, 1, 1),
        before_date:  Date.new(2026, 3, 31)
      )

      expect(messages.first).to include(id: 'msg1')
      expect(a_request(:get, messages_url).with(query: hash_including('q' => 'after:2026/01/01 before:2026/03/31')))
        .to have_been_made.once
    end

    it 'filters by label_ids when label is given',
       vcr: { cassette_name: 'emails/adapters/gmail/list_messages',
              record: :none, match_requests_on: %i[method path] } do
      messages = adapter.list_messages(max_results: 1, label: 'INBOX')

      expect(messages.first).to include(id: 'msg1')
      expect(a_request(:get, messages_url).with(query: hash_including('labelIds' => 'INBOX'))).to have_been_made.once
    end
  end

  describe '#message' do
    it 'returns the full message including a body string',
       vcr: { cassette_name: 'emails/adapters/gmail/get_message',
              record: :none, match_requests_on: %i[method path] } do
      message = adapter.message('msg1')

      expect(message).to include(
        id:      'msg1',
        subject: 'Job Application Update',
        from:    'hr@company.com',
        body:    a_kind_of(String)
      )
    end
  end

  describe '#search_messages' do
    it 'returns messages matching the query',
       vcr: { cassette_name: 'emails/adapters/gmail/list_messages',
              record: :none, match_requests_on: %i[method path] } do
      messages = adapter.search_messages('from:hr@company.com', max_results: 1)

      expect(messages.first).to include(id: 'msg1')
      expect(a_request(:get, messages_url).with(query: hash_including('q' => 'from:hr@company.com'))).to have_been_made.once
    end
  end

  describe '#labels' do
    it 'returns all labels with id, name, and type',
       vcr: { cassette_name: 'emails/adapters/gmail/get_labels',
              record: :none, match_requests_on: %i[method path] } do
      labels = adapter.labels

      expect(labels).to be_an(Array)
      expect(labels).to include(
        include(id: 'INBOX',   name: 'INBOX',        type: 'system'),
        include(id: 'Label_1', name: 'applications', type: 'user')
      )
    end
  end

  describe '#unread_count' do
    it 'returns the total number of unread messages',
       vcr: { cassette_name: 'emails/adapters/gmail/get_unread_count',
              record: :none, match_requests_on: %i[method path] } do
      count = adapter.unread_count

      expect(count).to eq(5)
    end
  end

  describe '#create_label' do
    it 'creates and returns a new label',
       vcr: { cassette_name: 'emails/adapters/gmail/create_label',
              record: :none, match_requests_on: %i[method path] } do
      label = adapter.create_label(name: 'job-applications')

      expect(label).to eq(id: 'Label_2', name: 'job-applications', type: 'user')
    end

    it 'returns the existing label when the name already exists',
       vcr: { cassette_name: 'emails/adapters/gmail/create_label_conflict',
              record: :none, match_requests_on: %i[method path] } do
      label = adapter.create_label(name: 'applications')

      expect(label).to include(id: 'Label_1', name: 'applications')
    end
  end

  describe '#modify_labels' do
    it 'adds labels to a message and returns the updated label list',
       vcr: { cassette_name: 'emails/adapters/gmail/modify_labels_add',
              record: :none, match_requests_on: %i[method path] } do
      result = adapter.modify_labels('msg1', add: [ 'Label_1' ])

      expect(result).to include(id: 'msg1', labels: [ 'INBOX', 'Label_1' ])
    end

    it 'removes labels from a message and returns the updated label list',
       vcr: { cassette_name: 'emails/adapters/gmail/modify_labels_remove',
              record: :none, match_requests_on: %i[method path] } do
      result = adapter.modify_labels('msg1', remove: [ 'INBOX' ])

      expect(result).to include(id: 'msg1', labels: [ 'Label_1' ])
    end

    it 'returns empty labels when a label-conflict error occurs',
       vcr: { cassette_name: 'emails/adapters/gmail/modify_labels_conflict_error',
              record: :none, match_requests_on: %i[method path] } do
      result = adapter.modify_labels('msg1', add: [ 'Label_1' ])

      expect(result).to eq(id: 'msg1', labels: [])
    end

    it 're-raises non-conflict client errors',
       vcr: { cassette_name: 'emails/adapters/gmail/modify_labels_other_error',
              record: :none, match_requests_on: %i[method path] } do
      expect { adapter.modify_labels('msg1', add: [ 'Label_999' ]) }
        .to raise_error(Google::Apis::ClientError)
    end
  end

  describe '#list_messages with offset' do
    it 'skips the first N messages using pagination',
       vcr: { cassette_name: 'emails/adapters/gmail/list_messages_with_offset',
              record: :none, match_requests_on: %i[method path] } do
      messages = adapter.list_messages(max_results: 1, offset: 1)

      expect(messages).to be_an(Array)
      expect(messages.first).to include(id: 'msg1')
    end
  end

  describe '#message with multipart body' do
    it 'extracts text/plain from multipart payload',
       vcr: { cassette_name: 'emails/adapters/gmail/get_message_multipart',
              record: :none, match_requests_on: %i[method path] } do
      message = adapter.message('msg1')

      expect(message).to include(
        id:   'msg1',
        body: a_kind_of(String)
      )
      expect(message[:body]).not_to be_empty
    end
  end

  describe '.from_env' do
    it 'raises NotConfigured when the OAuth client is missing from ENV' do
      ENV['GMAIL_API_CLIENT_SECRET'] = nil

      expect { described_class.from_env }
        .to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_SECRET/)
    end

    it 'raises NotConfigured when no token is stored' do
      GoogleOauthTokenRepository.delete('gmail')

      expect { described_class.from_env }
        .to raise_error(Emails::NotConfigured, /setup --providers=gmail/)
    end

    it 'ignores options and uses the server config' do
      adapter = described_class.from_env(client_file: '/nonexistent/client.json', store_file: '/nonexistent/store.json')

      expect(adapter).to be_a(described_class)
    end
  end

  describe '.reset' do
    it 'deletes the stored gmail token' do
      described_class.reset

      expect(GoogleOauthTokenRepository.load('gmail')).to be_nil
    end

    it 'keeps the drive token' do
      store_google_token('drive')

      described_class.reset

      expect(GoogleOauthTokenRepository.load('drive')).to be_present
    end

    it 'does not raise when no token is stored' do
      GoogleOauthTokenRepository.delete('gmail')

      expect { described_class.reset }.not_to raise_error
    end
  end

  describe '.test_connection' do
    it 'returns a success message when the connection works',
       vcr: { cassette_name: 'emails/adapters/gmail/test_connection',
              record: :none, match_requests_on: %i[method path] } do
      status = described_class.test_connection

      expect(status).to include('Gmail connection successful')
    end

    it 'returns an error message when the connection fails' do
      allow(described_class).to receive(:from_env).and_raise(StandardError, 'auth failed')

      expect(described_class.test_connection).to include('Gmail connection failed')
    end
  end

  describe 'delegation to the readers' do
    let(:json) { { 'Content-Type' => 'application/json' } }
    let(:base_url) { GmailHelpers::GMAIL_BASE_URL }

    it '#attachments lists the attachment metadata of the message' do
      payload = { filename: 'cv.pdf', mimeType: 'application/pdf', body: { attachmentId: 'att1', size: 12 } }
      stub_request(:get, %r{#{base_url}/messages/msg1\?format=full})
        .to_return(status: 200, headers: json, body: { id: 'msg1', payload: payload }.to_json)

      expect(adapter.attachments('msg1')).to eq([ { id: 'att1', filename: 'cv.pdf', mime_type: 'application/pdf', size: 12 } ])
    end

    it '#attachment returns the decoded attachment bytes' do
      stub_request(:get, "#{base_url}/messages/msg1/attachments/att1")
        .to_return(status: 200, headers: json, body: { size: 5, data: Base64.urlsafe_encode64('%PDF-') }.to_json)

      expect(adapter.attachment('msg1', 'att1')).to eq('%PDF-')
    end

    it '#inbox_message_ids_since returns the ids added to INBOX since the history id' do
      body = { history: [ { id: '1', messagesAdded: [ { message: { id: 'a' } } ] } ] }
      stub_request(:get, "#{base_url}/history").with(query: hash_including('startHistoryId' => '100'))
        .to_return(status: 200, headers: json, body: body.to_json)

      expect(adapter.inbox_message_ids_since('100')).to eq(%w[a])
    end

    it '#inbox_message_ids_after returns the ids received in the window' do
      from = Time.utc(2026, 1, 5)
      stub_request(:get, "#{base_url}/messages").with(query: hash_including('q' => "after:#{from.to_i} before:#{from.to_i + 60}"))
        .to_return(status: 200, headers: json, body: { messages: [ { id: 'a' } ] }.to_json)

      expect(adapter.inbox_message_ids_after(from, before: from + 60)).to eq(%w[a])
    end

    it '#fetch_message returns the full message' do
      payload = { mimeType: 'text/plain', headers: [ { name: 'Date', value: 'Mon, 5 Jan 2026 12:30:00 +0000' } ],
                  body: { data: Base64.urlsafe_encode64('hello') } }
      stub_request(:get, %r{#{base_url}/messages/m1\?format=full})
        .to_return(status: 200, headers: json, body: { id: 'm1', payload: payload }.to_json)

      expect(adapter.fetch_message('m1')).to include(id: 'm1', provider: 'gmail', body: 'hello')
    end

    it '#fetch_message raises when the message does not exist' do
      allow(adapter.instance_variable_get(:@service)).to receive(:get_user_message).and_return(nil)

      expect { adapter.fetch_message('m1') }.to raise_error(RuntimeError, 'Message not found: m1')
    end
  end
end

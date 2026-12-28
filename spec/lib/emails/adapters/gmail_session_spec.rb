require 'rails_helper'

RSpec.describe Emails::Adapters::GmailSession do
  include_context 'with gmail client from env'

  before { store_google_token('gmail') }

  describe '.from_env' do
    it 'returns an initialized GmailAdapter from the ENV client and the database token, with no EmailConnector' do
      expect(EmailConnector.count).to eq(0)

      expect(described_class.from_env).to be_a(Emails::Adapters::GmailAdapter)
    end

    context 'when the OAuth client is not configured' do
      let(:gmail_client_secret) { nil }

      it 'raises NotConfigured naming the missing variable' do
        expect { described_class.from_env }.to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_SECRET/)
      end
    end

    context 'when no token is stored' do
      before { GoogleOauthTokenRepository.delete('gmail') }

      it 'raises NotConfigured naming the setup command' do
        expect { described_class.from_env }.to raise_error(Emails::NotConfigured, /setup --providers=gmail/)
      end
    end
  end

  describe '.auth_from_env' do
    it 'returns a GmailAuth over the stored gmail token' do
      auth = described_class.auth_from_env

      expect(auth).to be_a(Emails::GmailAuth)
      expect(auth.credentials.refresh_token).to eq('test_refresh_token')
    end

    context 'when the OAuth client is not configured' do
      let(:gmail_client_id) { nil }

      it 'raises NotConfigured' do
        expect { described_class.auth_from_env }.to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_ID/)
      end
    end
  end

  describe '.reset' do
    before { store_google_token('drive') }

    it 'deletes the gmail token and keeps the drive one' do
      described_class.reset

      expect(GoogleOauthTokenRepository.load('gmail')).to be_nil
      expect(GoogleOauthTokenRepository.load('drive')).to be_present
    end

    it 'does not raise when no token is stored' do
      GoogleOauthTokenRepository.delete('gmail')

      expect { described_class.reset }.not_to raise_error
    end

    context 'without the OAuth client in ENV' do
      let(:gmail_client_id) { nil }
      let(:gmail_client_secret) { nil }

      it 'still clears the token' do
        described_class.reset

        expect(GoogleOauthTokenRepository.load('gmail')).to be_nil
      end
    end
  end

  describe '.test_connection' do
    it 'returns a success message when the connection works',
       vcr: { cassette_name: 'emails/adapters/gmail/test_connection',
              record: :none, match_requests_on: %i[method path] } do
      status = described_class.test_connection

      expect(status).to include('Gmail connection successful')
    end

    it 'probes the profile once with the already authorized adapter' do
      profile = stub_request(:get, "#{GmailHelpers::GMAIL_BASE_URL}/profile")
                .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                           body: { emailAddress: 'me@gmail.com', historyId: '1' }.to_json)

      expect(described_class.test_connection).to include('Gmail connection successful')
      expect(profile).to have_been_requested.once
    end

    it 'returns an error message when the connection fails' do
      allow(described_class).to receive(:from_env).and_raise(StandardError, 'auth failed')

      expect(described_class.test_connection).to include('Gmail connection failed')
    end
  end

  describe '.setup' do
    it 'uses the stored gmail token instead of starting the interactive flow' do
      expect { described_class.setup }.not_to raise_error
    end

    it 'starts the interactive gmail.modify authorization when only another key has a token' do
      GoogleOauthTokenRepository.delete('gmail')
      store_google_token('drive')

      expect { described_class.setup }
        .to raise_error(Emails::GmailAuth::InteractiveAuthorizationRequired, /gmail\.modify/)
    end

    context 'without the OAuth client in ENV' do
      let(:gmail_client_secret) { nil }

      it 'raises NotConfigured' do
        expect { described_class.setup }.to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_SECRET/)
      end
    end
  end
end

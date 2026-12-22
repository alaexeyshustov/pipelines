module GmailHelpers
  GMAIL_BASE_URL = 'https://gmail.googleapis.com/gmail/v1/users/me'.freeze
  # The OAuth client the server config (ENV) supplies. googleauth rejects a stored token issued to another client, so the
  # token JSON below carries the same CLIENT_ID.
  CLIENT_ID     = 'test_client_id.apps.googleusercontent.com'.freeze
  CLIENT_SECRET = 'test_client_secret'.freeze
  CLIENT_ENV    = %w[GMAIL_API_CLIENT_ID GMAIL_API_CLIENT_SECRET].freeze

  # The Gmail client is server config (ENV) and the token lives in the database, so the adapter is configured through
  # both; teardown_gmail restores ENV (the token row rolls back with the example's transaction).
  def setup_gmail
    @saved_gmail_env = ENV.values_at(*CLIENT_ENV)
    ENV['GMAIL_API_CLIENT_ID']     = CLIENT_ID
    ENV['GMAIL_API_CLIENT_SECRET'] = CLIENT_SECRET
    store_google_token('gmail')
    Emails.configure(gmail: {})
  end

  def teardown_gmail
    CLIENT_ENV.zip(@saved_gmail_env).each { |name, value| ENV[name] = value } if @saved_gmail_env
    Emails.instance_variable_set(:@provider_registry, nil)
  end

  # A valid, unexpired token in the encrypted table, as googleauth's token store holds it.
  def store_google_token(key, **overrides)
    scope = key == 'drive' ? 'https://www.googleapis.com/auth/drive.readonly' : 'https://www.googleapis.com/auth/gmail.modify'
    token = {
      'client_id'              => CLIENT_ID,
      'access_token'           => 'test_access_token',
      'refresh_token'          => 'test_refresh_token',
      'scope'                  => scope,
      'expiration_time_millis' => 9_999_999_999_999
    }.merge(overrides.transform_keys(&:to_s))
    GoogleOauthTokenRepository.store(key, token.to_json)
  end

  def gmail_message_json(id: 'msg1', subject: 'Test Subject', from: 'sender@example.com',
                         date: 'Mon, 1 Jan 2026 12:00:00 +0000')
    {
      id: id,
      threadId: "thread_#{id}",
      snippet: 'Test snippet',
      labelIds: [ 'INBOX' ],
      payload: {
        headers: [
          { name: 'Subject', value: subject },
          { name: 'From', value: from },
          { name: 'To', value: 'me@example.com' },
          { name: 'Date', value: date }
        ]
      }
    }.to_json
  end
end

RSpec.shared_context 'with gmail configured' do
  include GmailHelpers

  before { setup_gmail }
  after  { teardown_gmail }
end

# The Gmail OAuth client is server config (GMAIL_API_CLIENT_ID / GMAIL_API_CLIENT_SECRET), never request or row input.
# Override the lets to point an example somewhere else (nil unsets the variable). Tokens are stored per example with
# store_google_token and roll back with its transaction.
RSpec.shared_context 'with gmail client from env' do
  include GmailHelpers

  let(:gmail_client_id)     { GmailHelpers::CLIENT_ID }
  let(:gmail_client_secret) { GmailHelpers::CLIENT_SECRET }

  around do |example|
    saved = ENV.values_at(*GmailHelpers::CLIENT_ENV)
    ENV['GMAIL_API_CLIENT_ID']     = gmail_client_id
    ENV['GMAIL_API_CLIENT_SECRET'] = gmail_client_secret
    example.run
  ensure
    GmailHelpers::CLIENT_ENV.zip(saved).each { |name, value| ENV[name] = value }
  end
end

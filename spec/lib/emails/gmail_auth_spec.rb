require "rails_helper"

RSpec.describe Emails::GmailAuth do
  include_context "with gmail client from env"

  let(:scope) { Emails::Adapters::GmailSession::SCOPE }
  let(:token_key) { "gmail" }
  let(:callback_uri) { "http://localhost:3000/settings/email_connectors/oauth_callback" }
  let(:token_url) { "https://oauth2.googleapis.com/token" }
  let(:output) { StringIO.new }
  let(:client_id) { Google::Auth::ClientId.new(gmail_client_id.to_s, gmail_client_secret.to_s) }
  let(:auth) do
    described_class.new(client_id:, token_store: GoogleOauthTokenRepository, token_key:, scope:, output:)
  end

  def stored(key) = GoogleOauthTokenRepository.load(key)&.then { |json| JSON.parse(json) }

  def stub_token_endpoint(body = { access_token: "at", refresh_token: "rt", expires_in: 3600, token_type: "Bearer" })
    stub_request(:post, token_url).to_return(
      status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json
    )
  end

  describe ".from_env" do
    it "builds the authorizer for the OAuth client in ENV" do
      expect(described_class.from_env(token_key:, scope:)).to be_a(described_class)
    end

    context "when GMAIL_API_CLIENT_ID is unset" do
      let(:gmail_client_id) { nil }

      it "names the variable, and only that one" do
        expect { described_class.from_env(token_key:, scope:) }
          .to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_ID/) do |error|
            expect(error.message).not_to include("GMAIL_API_CLIENT_SECRET")
          end
      end
    end

    context "when GMAIL_API_CLIENT_SECRET is blank" do
      let(:gmail_client_secret) { "  " }

      it "counts it as missing" do
        expect { described_class.from_env(token_key:, scope:) }
          .to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_SECRET/)
      end
    end

    context "when the client id is unset and the secret is set" do
      let(:gmail_client_id) { "" }
      let(:gmail_client_secret) { "super-secret-value" }

      it "never includes the secret value" do
        expect { described_class.from_env(token_key:, scope:) }.to raise_error(Emails::NotConfigured) do |error|
          expect(error.message).not_to include("super-secret-value")
        end
      end
    end

    context "when both variables are unset" do
      let(:gmail_client_id) { nil }
      let(:gmail_client_secret) { nil }

      it "names both" do
        expect { described_class.from_env(token_key:, scope:) }
          .to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_ID.*GMAIL_API_CLIENT_SECRET/)
      end
    end

    # A wiring bug, not a configuration gap: NotConfigured would turn it into a quiet "skipped".
    it "raises a wiring error naming config/initializers/emails.rb when no token store is injected" do
      allow(described_class).to receive(:token_store).and_return(nil)

      expect { described_class.from_env(token_key:, scope:) }.to raise_error do |error|
        expect(error).not_to be_a(Emails::NotConfigured)
        expect(error.message).to include("config/initializers/emails.rb")
      end
    end
  end

  describe ".forget" do
    it "deletes the given key and keeps the others" do
      store_google_token("gmail")
      store_google_token("drive")

      described_class.forget("drive")

      expect(GoogleOauthTokenRepository.load("drive")).to be_nil
      expect(GoogleOauthTokenRepository.load("gmail")).to be_present
    end

    it "raises the wiring error, not NotConfigured, when no token store is injected" do
      allow(described_class).to receive(:token_store).and_return(nil)

      expect { described_class.forget("drive") }.to raise_error(RuntimeError, /config\/initializers\/emails\.rb/) do |error|
        expect(error).not_to be_a(Emails::NotConfigured)
      end
    end
  end

  describe "#authorization_url" do
    it "carries the OAuth client id from ENV and the caller's state" do
      url = described_class.from_env(token_key:, scope:)
                           .authorization_url(callback_uri:, state: "csrf-token")
      params = Rack::Utils.parse_query(URI(url).query)

      expect(url).to start_with("https://accounts.google.com/o/oauth2/auth")
      expect(params).to include("client_id" => gmail_client_id, "state" => "csrf-token", "redirect_uri" => callback_uri)
    end

    context "with another client id in ENV" do
      let(:gmail_client_id) { "other-client.apps.googleusercontent.com" }

      it "uses that one" do
        url = described_class.from_env(token_key:, scope:).authorization_url(callback_uri:, state: "s")

        expect(Rack::Utils.parse_query(URI(url).query)["client_id"]).to eq("other-client.apps.googleusercontent.com")
      end
    end
  end

  describe "#credentials" do
    it "raises NotConfigured naming the key and the setup command when no row is stored" do
      expect { auth.credentials }
        .to raise_error(Emails::NotConfigured, /gmail.*bin\/pipeline setup --providers=gmail/m)
    end

    it "names the drive key for a drive token" do
      drive_auth = described_class.new(client_id:, token_store: GoogleOauthTokenRepository, token_key: "drive", scope:, output:)

      expect { drive_auth.credentials }
        .to raise_error(Emails::NotConfigured, /bin\/pipeline setup --providers=drive/)
    end

    it "opens neither a socket nor a browser and makes no request when no row is stored" do
      expect { auth.credentials }.to raise_error(Emails::NotConfigured)

      expect(output.string).to be_empty
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "returns the stored credentials" do
      store_google_token("gmail")

      credentials = auth.credentials

      expect(credentials).to be_a(Signet::OAuth2::Client)
      expect(credentials.refresh_token).to eq("test_refresh_token")
    end

    it "raises without opening a browser when interactive auth would be required in test" do
      expect { auth.credentials(interactive: true) }
        .to raise_error(described_class::InteractiveAuthorizationRequired, %r{https://accounts\.google\.com/o/oauth2/auth})
    end

    it "returns a stored token without starting the interactive flow" do
      store_google_token("gmail")

      expect(auth.credentials(interactive: true).refresh_token).to eq("test_refresh_token")
      expect(output.string).to be_empty
    end

    it "writes a refreshed token back, keeping the original refresh token" do
      store_google_token("gmail", access_token: "old-access", refresh_token: "original-refresh", expiration_time_millis: 1)
      stub_token_endpoint({ access_token: "new-access", expires_in: 3600, token_type: "Bearer" })

      auth.credentials.fetch_access_token!

      expect(stored("gmail")).to include("access_token" => "new-access", "refresh_token" => "original-refresh")
    end
  end

  describe "#exchange_code" do
    before { stub_token_endpoint }

    it "stores the token under its own key and leaves the other key alone" do
      store_google_token("drive", refresh_token: "drive-refresh")

      auth.exchange_code(code: "4/abc", callback_uri:)

      expect(stored("gmail")).to include("access_token" => "at", "refresh_token" => "rt")
      expect(stored("drive")).to include("refresh_token" => "drive-refresh")
    end

    it "returns the credentials" do
      expect(auth.exchange_code(code: "4/abc", callback_uri:)).to be_a(Signet::OAuth2::Client)
    end
  end
end

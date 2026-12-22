require "rails_helper"

RSpec.describe GoogleOauthTokenRepository do
  let(:token_json) { { access_token: "at-1", refresh_token: "refresh-secret-1" }.to_json }

  def raw_token(key)
    ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql([ "SELECT token FROM google_oauth_tokens WHERE key = ?", key ])
    )
  end

  def row_count = ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM google_oauth_tokens")

  describe ".load" do
    it "returns nil for an unknown key" do
      expect(described_class.load("gmail")).to be_nil
    end

    it "raises Emails::NotConfigured naming the key, never the value, for a plaintext row" do
      ActiveRecord::Base.connection.execute(
        "INSERT INTO google_oauth_tokens (key, token, created_at, updated_at) " \
        "VALUES ('gmail', 'plaintext-refresh-secret', datetime('now'), datetime('now'))"
      )

      expect { described_class.load("gmail") }.to raise_error(Emails::NotConfigured) do |error|
        expect(error.message).to include("gmail")
        expect(error.message).not_to include("plaintext-refresh-secret")
      end
    end
  end

  describe ".load with a missing encryption key" do
    it "raises Emails::NotConfigured naming the key and the error class, never a value" do
      allow(GoogleOauthToken).to receive(:find_by)
        .and_raise(ActiveRecord::Encryption::Errors::Configuration, "Missing Active Record encryption credential")

      expect { described_class.load("drive") }.to raise_error(Emails::NotConfigured) do |error|
        expect(error.message).to include("drive", "ActiveRecord::Encryption::Errors::Configuration")
        expect(error.message).not_to include("Missing Active Record encryption credential")
      end
    end
  end

  describe ".store" do
    it "round-trips the token" do
      described_class.store("gmail", token_json)

      expect(described_class.load("gmail")).to eq(token_json)
    end

    it "keeps one row holding the newer token when storing twice" do
      newer = { access_token: "at-2", refresh_token: "refresh-secret-1" }.to_json

      described_class.store("gmail", token_json)
      described_class.store("gmail", newer)

      expect(row_count).to eq(1)
      expect(described_class.load("gmail")).to eq(newer)
    end

    it "stores the token as ciphertext at rest" do
      described_class.store("gmail", token_json)

      expect(raw_token("gmail")).not_to include("refresh-secret-1")
    end
  end

  describe ".delete" do
    it "removes only its own key" do
      described_class.store("gmail", token_json)
      described_class.store("drive", token_json)

      described_class.delete("gmail")

      expect(described_class.load("gmail")).to be_nil
      expect(described_class.load("drive")).to eq(token_json)
    end

    it "does nothing for a missing key" do
      expect { described_class.delete("gmail") }.not_to raise_error
    end
  end
end

require "google/apis/gmail_v1"
require "googleauth"

module Emails
  module Adapters
    # The Gmail OAuth flow: the client comes from ENV (GMAIL_API_CLIENT_ID / GMAIL_API_CLIENT_SECRET) and the token
    # from the encrypted google_oauth_tokens table under the "gmail" key (Emails::GmailAuth.token_store).
    module GmailSession
      APPLICATION_NAME = "Application Pipeline".freeze
      SCOPE = [ "https://www.googleapis.com/auth/gmail.modify" ].freeze
      TOKEN_KEY = Emails::GMAIL

      def self.setup
        Rails.logger.debug { <<~INSTRUCTIONS }
          Gmail setup:
          1. Create a project in Google Cloud Console.
          2. Enable the Gmail API for your project.
          3. Create an OAuth 2.0 client and set GMAIL_API_CLIENT_ID and GMAIL_API_CLIENT_SECRET.

          Launching the OAuth authorization flow (a stored Gmail token is kept; run reset first to replace it)...
        INSTRUCTIONS
        auth_from_env.credentials(interactive: true)
        Rails.logger.debug "✓ Gmail OAuth token saved."
      end

      def self.test_connection
        from_env.profile
        "✓ Gmail connection successful"
      rescue StandardError => error
        "ERROR: Gmail connection failed - #{error.message}"
      end

      # Forgets the stored Gmail token. It needs no OAuth client and does not revoke the grant at Google.
      def self.reset
        GmailAuth.forget(TOKEN_KEY)
        Rails.logger.debug "✓ Stored Gmail token cleared"
      end

      # The OAuth client is server config (ENV), never request or row input.
      def self.from_env
        adapter = GmailAdapter.new(auth: auth_from_env)
        adapter.on_init
        adapter
      end

      # The OAuth flow over the configured client and SCOPE; the web setup uses it for the authorization URL and
      # code exchange.
      def self.auth_from_env
        GmailAuth.from_env(token_key: TOKEN_KEY, scope: SCOPE)
      end
    end
  end
end

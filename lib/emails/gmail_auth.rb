require "google/apis/gmail_v1"
require "googleauth"
require "socket"
require "cgi"
require "securerandom"

module Emails
  class GmailAuth
    class InteractiveAuthorizationRequired < StandardError; end
    class CallbackTimeout < StandardError; end
    class InvalidState < StandardError; end
    class MissingCode < StandardError; end

    ACCEPT_TIMEOUT = 120
    # The OAuth client is server config (ENV), never request or row input.
    CLIENT_ENV = %w[GMAIL_API_CLIENT_ID GMAIL_API_CLIENT_SECRET].freeze

    class << self
      # The store the OAuth tokens live in (load, store, delete: googleauth's duck type). lib/emails is infra and cannot
      # reference app/repositories, so config/initializers/emails.rb injects GoogleOauthTokenRepository (ADR 0022).
      attr_accessor :token_store

      # The flow for the OAuth client in ENV and the token stored under +token_key+ ("gmail" or "drive").
      def from_env(token_key:, scope:)
        new(client_id: client_id_from_env, token_store: wired_store, token_key:, scope:)
      end

      # Deletes the token stored under +token_key+, so the next interactive setup starts a fresh authorization.
      def forget(token_key)
        wired_store.delete(token_key)
      end

      private

      # A nil store is a wiring bug, not a configuration gap: it must not read as NotConfigured, which callers skip.
      def wired_store
        token_store or raise "Emails::GmailAuth.token_store is not wired: config/initializers/emails.rb must set it"
      end

      # Names only the missing variables, never a value.
      def client_id_from_env
        missing = CLIENT_ENV.select { |name| ENV[name].blank? }
        unless missing.empty?
          raise Emails::NotConfigured, "Missing Google OAuth client: set #{missing.join(' and ')}"
        end

        Google::Auth::ClientId.new(ENV.fetch("GMAIL_API_CLIENT_ID"), ENV.fetch("GMAIL_API_CLIENT_SECRET"))
      end
    end

    def initialize(client_id:, token_store:, token_key:, scope:, output: $stderr, accept_timeout: ACCEPT_TIMEOUT)
      @client_id      = client_id
      @token_store    = token_store
      @token_key      = token_key
      @scope          = scope
      @output         = output
      @accept_timeout = accept_timeout
    end

    # The stored credentials. With none stored this raises Emails::NotConfigured, so jobs and web requests never
    # block on a browser flow. Only the CLI setup path passes interactive: true, which opens the browser and waits
    # for the OAuth callback on a local socket.
    def credentials(interactive: false)
      return stored_credentials unless interactive

      interactive_credentials
    end

    def authorization_url(callback_uri:, state:)
      build_authorizer(callback_uri:).get_authorization_url(base_url: callback_uri, state:)
    end

    def exchange_code(code:, callback_uri:)
      build_authorizer(callback_uri:).get_and_store_credentials_from_code(
        user_id: @token_key, code:, base_url: callback_uri
      )
    end

    private

    def stored_credentials
      # The callback URI is only used by the authorization flow, which this path never starts.
      build_authorizer(callback_uri: "http://localhost").get_credentials(@token_key) ||
        raise(Emails::NotConfigured,
              "No stored Google token for #{@token_key}: run `bin/pipeline setup --providers=#{@token_key}`")
    end

    # The loopback server is closed on every path: a stored token, a finished or failed flow, or an authorizer
    # that cannot be built.
    def interactive_credentials
      tcp_server   = TCPServer.new("localhost", 0)
      callback_uri = "http://localhost:#{tcp_server.addr[1]}"
      authorizer   = build_authorizer(callback_uri:)
      authorizer.get_credentials(@token_key) || perform_interactive_auth(authorizer, tcp_server, callback_uri)
    ensure
      tcp_server&.close
    end

    def perform_interactive_auth(authorizer, tcp_server, callback_uri)
      state = SecureRandom.urlsafe_base64(32)
      url   = authorizer.get_authorization_url(base_url: callback_uri, state:)
      announce("Opening browser for authorization...", url)

      require_interactive_auth!(url)
      open_authorization_url(url)
      announce("Waiting for authorization callback...")
      code = CallbackReceiver.new(server: tcp_server, state:, timeout: @accept_timeout).code
      authorizer.get_and_store_credentials_from_code(user_id: @token_key, code:, base_url: callback_uri)
    end

    def announce(*lines)
      lines.each { |line| @output.puts line }
    end

    def require_interactive_auth!(url)
      return if interactive_authorization_allowed?

      raise InteractiveAuthorizationRequired,
            "Interactive Gmail authorization is disabled in test. Generated authorization URL: #{url}"
    end

    def build_authorizer(callback_uri:)
      Google::Auth::UserAuthorizer.new(@client_id, @scope, @token_store, callback_uri:)
    end

    def interactive_authorization_allowed?
      !defined?(Rails) || !Rails.env.test?
    end

    def open_authorization_url(url)
      !!(system("open", url, err: File::NULL) || system("xdg-open", url, err: File::NULL))
    end
  end
end

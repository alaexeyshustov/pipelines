require "net/http"
require "json"

module Emails
  module Adapters
    # Minimal Drive v3 client (files.get metadata + alt=media) over Net::HTTP. The google-apis Drive gem is
    # not bundled; the OAuth token comes from the shared googleauth flow (Emails::GmailAuth) with the
    # drive.readonly scope, stored in the google_oauth_tokens table under the "drive" key.
    class DriveFileFetcher
      class Error < StandardError; end
      class NotConfigured < Error; end

      File = Data.define(:data, :filename, :mime_type)
      Entry = Data.define(:id, :name, :mime_type, :md5, :modified_time, :web_view_link)

      FOLDER_MIME = "application/vnd.google-apps.folder".freeze
      GOOGLE_DOC_MIME = "application/vnd.google-apps.document".freeze
      DOCX_MIME = "application/vnd.openxmlformats-officedocument.wordprocessingml.document".freeze
      LIST_FIELDS = "nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime,webViewLink)".freeze

      FOLDER_ID = /\A[\w-]+\z/

      SCOPE = [ "https://www.googleapis.com/auth/drive.readonly" ].freeze
      BASE_URL = "https://www.googleapis.com/drive/v3/files".freeze

      # The key of the Drive grant in the token table, apart from the Gmail one: both use the same OAuth client.
      TOKEN_KEY = "drive".freeze

      # CLI setup (bin/pipeline setup --providers=drive): forgets any stored Drive token, then runs the interactive
      # drive.readonly authorization, which stores the token from_env expects. Forgetting first lets a dead token
      # (a rotated client, an expired refresh token) be replaced.
      def self.setup
        auth = GmailAuth.from_env(token_key: TOKEN_KEY, scope: SCOPE)
        GmailAuth.forget(TOKEN_KEY)
        auth.credentials(interactive: true)
        nil
      rescue Emails::NotConfigured => e
        raise NotConfigured, "Google Drive is not configured: #{e.message}"
      end

      def self.from_env
        auth = GmailAuth.from_env(token_key: TOKEN_KEY, scope: SCOPE)
        # Loaded once, here: raises NotConfigured now, not on the first request, when no Drive token is stored.
        new(access_token: token_provider(auth.credentials))
      rescue Emails::NotConfigured => e
        raise NotConfigured, "Google Drive is not configured: #{e.message}"
      end

      # The access token of the given credentials while they are valid; once they expire, refreshed (googleauth's
      # on_refresh writes the new token back to the table).
      def self.token_provider(credentials)
        lambda {
          credentials.fetch_access_token! if credentials.expired?
          credentials.access_token.to_s
        }
      end

      def initialize(access_token:)
        @access_token = access_token
      end

      # +name+ and +mime_type+ are known from #scan; given both, the metadata request is skipped.
      def fetch(file_id, name: nil, mime_type: nil)
        unless name && mime_type
          meta = JSON.parse(get(file_id, fields: "name,mimeType"))
          name = meta.fetch("name") # steep:ignore
          mime_type = meta.fetch("mimeType") # steep:ignore
        end
        return File.new(data: get(file_id, alt: "media"), filename: name, mime_type: mime_type) unless mime_type == GOOGLE_DOC_MIME

        File.new(data: export(file_id), filename: name.downcase.end_with?(".docx") ? name : "#{name}.docx", mime_type: DOCX_MIME)
      end

      # A Google Doc exported as docx (native Docs have no bytes of their own).
      def export(file_id)
        get(file_id, "export", mimeType: DOCX_MIME)
      end

      # Every non-folder file under the given folders, recursively; a file reachable twice is returned once.
      def scan(folder_ids)
        seen = Set.new # : Set[String]
        entries = {} # : Hash[String, Entry]
        folder_ids.each { |folder_id| collect(folder_id, seen, entries) }
        entries.values
      end

      # The given folders whose own listing is empty. Drive answers a revoked, deleted or mistyped folder id with an
      # empty listing rather than an error, so only this tells such an id from a folder that has content.
      def empty_folders(folder_ids)
        folder_ids.select { |folder_id| list_children(folder_id).empty? }
      end

      private

      def collect(folder_id, seen, entries)
        return unless seen.add?(folder_id)

        folders, files = list_children(folder_id).partition { |entry| entry.mime_type == FOLDER_MIME }
        files.each { |entry| entries[entry.id] ||= entry }
        folders.each { |folder| collect(folder.id, seen, entries) }
      end

      def list_children(folder_id)
        entries = [] # : Array[Entry]
        page_token = nil
        loop do
          page = JSON.parse(list_page(folder_id, page_token))
          entries.concat(Array(page["files"]).map { |attrs| entry(attrs) }) # steep:ignore
          page_token = page["nextPageToken"] # steep:ignore
          return entries unless page_token
        end
      end

      def list_page(folder_id, page_token)
        raise Error, "Invalid Drive folder id: #{folder_id.inspect}" unless folder_id.match?(FOLDER_ID)

        params = { q: "'#{folder_id}' in parents and trashed=false", fields: LIST_FIELDS, pageSize: 1000,
                   includeItemsFromAllDrives: true }
        params[:pageToken] = page_token if page_token
        get(nil, **params)
      end

      def entry(attrs)
        Entry.new(id: attrs.fetch("id").to_s, name: attrs.fetch("name").to_s, mime_type: attrs.fetch("mimeType").to_s,
                  md5: attrs["md5Checksum"], modified_time: attrs["modifiedTime"], web_view_link: attrs["webViewLink"])
      end

      def get(file_id, action = nil, **params)
        uri = URI([ BASE_URL, file_id && URI.encode_uri_component(file_id), action ].compact.join("/"))
        # files.export declares only fileId and mimeType; every other call takes supportsAllDrives.
        params = params.merge(supportsAllDrives: true) unless action == "export"
        uri.query = URI.encode_www_form(params)
        response = request(uri)
        unless response.is_a?(Net::HTTPSuccess)
          raise Error, "Drive request failed (#{response.code}): #{response.body.to_s.truncate(500)}"
        end

        response.body.to_s
      end

      def request(uri)
        request = Net::HTTP::Get.new(uri)
        request["Authorization"] = "Bearer #{@access_token.call}"
        Net::HTTP.start(uri.host.to_s, uri.port, use_ssl: true) { |http| http.request(request) }
      end
    end
  end
end

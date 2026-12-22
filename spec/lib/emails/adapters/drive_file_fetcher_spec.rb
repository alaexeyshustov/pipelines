require "rails_helper"

RSpec.describe Emails::Adapters::DriveFileFetcher do
  subject(:fetcher) { described_class.new(access_token: -> { "tok" }) }

  it "fetches file name, mime type and bytes with a bearer token" do
    stub_request(:get, "https://www.googleapis.com/drive/v3/files/f1?fields=name,mimeType&supportsAllDrives=true")
      .with(headers: { "Authorization" => "Bearer tok" })
      .to_return(status: 200, body: { name: "cv.pdf", mimeType: "application/pdf" }.to_json)
    stub_request(:get, "https://www.googleapis.com/drive/v3/files/f1?alt=media&supportsAllDrives=true")
      .with(headers: { "Authorization" => "Bearer tok" })
      .to_return(status: 200, body: "%PDF-")

    file = fetcher.fetch("f1")
    expect([ file.data, file.filename, file.mime_type ]).to eq([ "%PDF-", "cv.pdf", "application/pdf" ])
  end

  it "raises a clear error on a failed request, with the response body" do
    stub_request(:get, %r{drive/v3/files/gone}).to_return(status: 404, body: '{"error":{"message":"File not found: gone"}}')
    expect { fetcher.fetch("gone") }.to raise_error(described_class::Error, /404.*File not found: gone/)
  end

  it "skips the metadata request when the name and mime type are already known from the scan" do
    media = stub_request(:get, "https://www.googleapis.com/drive/v3/files/f1?alt=media&supportsAllDrives=true")
      .to_return(status: 200, body: "%PDF-")

    file = fetcher.fetch("f1", name: "cv.pdf", mime_type: "application/pdf")

    expect([ file.data, file.filename, file.mime_type ]).to eq([ "%PDF-", "cv.pdf", "application/pdf" ])
    expect(media).to have_been_requested
    expect(WebMock).not_to have_requested(:get, /fields=name/)
  end

  it "refuses a folder id that could break out of the query, without a request" do
    expect { fetcher.scan([ "root' or name contains 'x" ]) }.to raise_error(described_class::Error, /folder id/i)
    expect(WebMock).not_to have_requested(:get, "https://www.googleapis.com/drive/v3/files")
  end

  describe ".token_provider" do
    def credentials(access_token:, expires_at:)
      Signet::OAuth2::Client.new(
        token_credential_uri: "https://oauth2.googleapis.com/token", client_id: "cid", client_secret: "secret",
        refresh_token: "refresh", access_token: access_token, expires_at: expires_at
      )
    end

    it "returns the access token of the given credentials without a request while they are valid" do
      provider = described_class.token_provider(credentials(access_token: "tok", expires_at: 1.hour.from_now))

      expect([ provider.call, provider.call ]).to eq(%w[tok tok])
      expect(WebMock).not_to have_requested(:post, "https://oauth2.googleapis.com/token")
    end

    it "refreshes expired credentials once and returns the new token" do
      refresh = stub_request(:post, "https://oauth2.googleapis.com/token")
                .to_return(status: 200, body: { access_token: "fresh", expires_in: 3600 }.to_json,
                           headers: { "Content-Type" => "application/json" })
      provider = described_class.token_provider(credentials(access_token: "stale", expires_at: 1.minute.ago))

      expect([ provider.call, provider.call ]).to eq(%w[fresh fresh])
      expect(refresh).to have_been_requested.once
    end
  end

  describe "#scan" do
    let(:fields) { "nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime,webViewLink)" }

    def stub_children(folder_id, files, page_token: nil, next_token: nil)
      query = { q: "'#{folder_id}' in parents and trashed=false", fields: fields, pageSize: 1000, supportsAllDrives: true,
                includeItemsFromAllDrives: true }
      query[:pageToken] = page_token if page_token
      body = { files: files }
      body[:nextPageToken] = next_token if next_token
      stub_request(:get, "https://www.googleapis.com/drive/v3/files").with(query: query)
        .to_return(status: 200, body: body.to_json)
    end

    def file(id, **attrs)
      { id: id, name: "#{id}.pdf", mimeType: "application/pdf", md5Checksum: "md5-#{id}",
        modifiedTime: "2026-01-01T00:00:00.000Z", webViewLink: "https://drive.google.com/file/d/#{id}/view" }.merge(attrs)
    end

    it "lists files recursively across pages, descending into subfolders once" do
      stub_children("root", [ file("a"), { id: "sub", name: "sub", mimeType: described_class::FOLDER_MIME } ],
                    next_token: "p2")
      stub_children("root", [ file("b") ], page_token: "p2")
      stub_children("sub", [ file("c"), { id: "root", name: "loop", mimeType: described_class::FOLDER_MIME } ])

      entries = fetcher.scan([ "root" ])

      expect(entries.map(&:id)).to eq(%w[a b c])
      expect(entries.first).to have_attributes(
        name: "a.pdf", mime_type: "application/pdf", md5: "md5-a",
        modified_time: "2026-01-01T00:00:00.000Z", web_view_link: "https://drive.google.com/file/d/a/view"
      )
    end

    it "returns each file once when folders overlap" do
      stub_children("f1", [ file("a"), { id: "f2", name: "f2", mimeType: described_class::FOLDER_MIME } ])
      stub_children("f2", [ file("a") ])

      expect(fetcher.scan(%w[f1 f2]).map(&:id)).to eq(%w[a])
    end
  end

  describe "#empty_folders" do
    def stub_children(folder_id, files)
      stub_request(:get, "https://www.googleapis.com/drive/v3/files")
        .with(query: hash_including(q: "'#{folder_id}' in parents and trashed=false"))
        .to_return(status: 200, body: { files: files }.to_json)
    end

    it "returns the folders whose own listing is empty (revoked, deleted or mistyped ids look like that)" do
      stub_children("full", [ { id: "a", name: "a.pdf", mimeType: "application/pdf" } ])
      stub_children("revoked", [])

      expect(fetcher.empty_folders(%w[full revoked])).to eq(%w[revoked])
    end

    it "does not report a folder that has only subfolders" do
      stub_children("outer", [ { id: "inner", name: "inner", mimeType: described_class::FOLDER_MIME } ])

      expect(fetcher.empty_folders(%w[outer])).to eq([])
    end
  end

  describe "Google Docs" do
    it "exports a native document as docx, both via #export and #fetch" do
      export = stub_request(:get, "https://www.googleapis.com/drive/v3/files/g1/export")
        .with(query: { mimeType: described_class::DOCX_MIME }, headers: { "Authorization" => "Bearer tok" })
        .to_return(status: 200, body: "docx-bytes")
      stub_request(:get, "https://www.googleapis.com/drive/v3/files/g1?fields=name,mimeType&supportsAllDrives=true")
        .to_return(status: 200, body: { name: "Notes", mimeType: described_class::GOOGLE_DOC_MIME }.to_json)

      expect(fetcher.export("g1")).to eq("docx-bytes")
      file = fetcher.fetch("g1")
      expect([ file.data, file.filename, file.mime_type ]).to eq([ "docx-bytes", "Notes.docx", described_class::DOCX_MIME ])
      expect(export).to have_been_requested.twice
    end
  end

  describe ".from_env" do
    include_context "with gmail client from env"

    let(:counting_store_class) do
      stub_const("CountingTokenStore", Class.new do
        attr_reader :loads

        def initialize = @loads = []
        def load(key) = (@loads << key; GoogleOauthTokenRepository.load(key))
        def store(key, token) = GoogleOauthTokenRepository.store(key, token)
        def delete(key) = GoogleOauthTokenRepository.delete(key)
      end)
    end

    it "builds a fetcher over the stored drive token" do
      store_google_token("drive", access_token: "drive-access")
      media = stub_request(:get, "https://www.googleapis.com/drive/v3/files/f1?alt=media&supportsAllDrives=true")
              .with(headers: { "Authorization" => "Bearer drive-access" })
              .to_return(status: 200, body: "%PDF-")

      described_class.from_env.fetch("f1", name: "cv.pdf", mime_type: "application/pdf")

      expect(media).to have_been_requested
    end

    it "reads the token store once for one fetch" do
      store_google_token("drive", access_token: "drive-access")
      stub_request(:get, "https://www.googleapis.com/drive/v3/files/f1?alt=media&supportsAllDrives=true")
        .to_return(status: 200, body: "%PDF-")
      store = counting_store_class.new
      allow(Emails::GmailAuth).to receive(:token_store).and_return(store)

      described_class.from_env.fetch("f1", name: "cv.pdf", mime_type: "application/pdf")

      expect(store.loads).to eq(%w[drive])
    end

    it "raises NotConfigured when no drive token is stored" do
      expect { described_class.from_env }.to raise_error(described_class::NotConfigured, /not configured/i)
    end

    it "raises NotConfigured when only the gmail token is stored" do
      store_google_token("gmail")

      expect { described_class.from_env }.to raise_error(described_class::NotConfigured)
    end

    context "without the OAuth client in ENV" do
      let(:gmail_client_id) { nil }
      let(:gmail_client_secret) { nil }

      it "raises NotConfigured even with a stored drive token" do
        store_google_token("drive")

        expect { described_class.from_env }.to raise_error(described_class::NotConfigured)
      end
    end
  end

  describe ".setup" do
    include_context "with gmail client from env"

    it "starts the interactive drive.readonly authorization even when only a gmail token is stored" do
      store_google_token("gmail")

      expect { described_class.setup }
        .to raise_error(Emails::GmailAuth::InteractiveAuthorizationRequired, /drive\.readonly/)
    end

    it "starts the flow again when a drive token is stored, discarding it, and leaves the gmail token alone" do
      store_google_token("drive")
      store_google_token("gmail")

      expect { described_class.setup }.to raise_error(Emails::GmailAuth::InteractiveAuthorizationRequired)

      expect(GoogleOauthTokenRepository.load("drive")).to be_nil
      expect(GoogleOauthTokenRepository.load("gmail")).to be_present
    end

    it "returns nil once the authorization completes" do
      calls = []
      auth = Struct.new(:calls) { def credentials(**opts) = calls << opts }.new(calls)
      allow(Emails::GmailAuth).to receive(:from_env).and_return(auth)

      expect(described_class.setup).to be_nil
      expect(calls).to eq([ { interactive: true } ])
    end

    context "without the OAuth client in ENV" do
      let(:gmail_client_secret) { nil }

      it "wraps the NotConfigured message as a Drive NotConfigured naming the variable" do
        expect { described_class.setup }
          .to raise_error(described_class::NotConfigured, /Google Drive is not configured: .*GMAIL_API_CLIENT_SECRET/)
      end

      it "keeps the stored drive token: the client is checked before the token is forgotten" do
        store_google_token("drive")

        expect { described_class.setup }
          .to raise_error(described_class::NotConfigured, /GMAIL_API_CLIENT_SECRET/)

        expect(GoogleOauthTokenRepository.load("drive")).to be_present
      end
    end
  end
end

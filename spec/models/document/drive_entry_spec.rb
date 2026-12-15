require "rails_helper"

RSpec.describe Document::DriveEntry do
  subject(:drive_entry) { described_class.new(entry) }

  let(:entry) do
    Emails::Adapters::DriveFileFetcher::Entry.new(id: "f1", name: "notes.pdf", mime_type: "application/pdf", md5: md5,
                                                  modified_time: "2026-01-01T00:00:00Z", web_view_link: "https://drive/f1")
  end
  let(:md5) { "abc" }

  describe "#supported?" do
    it "is true for a type the text extractor reads" do
      expect(drive_entry.supported?).to be(true)
    end

    it "is true for a Google Doc, exported as docx" do
      expect(described_class.new(entry.with(mime_type: Emails::Adapters::DriveFileFetcher::GOOGLE_DOC_MIME)).supported?).to be(true)
    end

    it "is false for any other type" do
      expect(described_class.new(entry.with(mime_type: "application/zip", name: "a.zip")).supported?).to be(false)
    end
  end

  describe "#mime_type" do
    it "exports Google Docs as docx" do
      google_doc = entry.with(mime_type: Emails::Adapters::DriveFileFetcher::GOOGLE_DOC_MIME)

      expect(described_class.new(google_doc).mime_type).to eq(Document::FileType::DOCX)
    end

    it "keeps a specific type" do
      expect(drive_entry.mime_type).to eq("application/pdf")
    end

    it "infers a generic type from the file name" do
      generic = entry.with(mime_type: "application/octet-stream", name: "notes.txt")

      expect(described_class.new(generic).mime_type).to eq("text/plain")
    end
  end

  describe "#version" do
    it "is Drive's md5 while the file has one, even with a modifiedTime" do
      expect(drive_entry.version).to eq("abc")
    end

    context "when the file has no md5" do
      let(:md5) { nil }

      it "is the modifiedTime" do
        expect(drive_entry.version).to eq("2026-01-01T00:00:00Z")
      end
    end
  end

  describe "#unchanged?" do
    it "compares Drive's md5" do
      expect(drive_entry.unchanged?(Document.new(source_ref: { "md5" => "abc" }))).to be(true)
      expect(drive_entry.unchanged?(Document.new(source_ref: { "md5" => "other" }))).to be(false)
    end

    it "ignores modifiedTime while the file has an md5" do
      document = Document.new(source_ref: { "md5" => "other", "modified_time" => "2026-01-01T00:00:00Z" })

      expect(drive_entry.unchanged?(document)).to be(false)
    end

    context "when the file has no md5" do
      let(:md5) { nil }

      it "compares modifiedTime" do
        expect(drive_entry.unchanged?(Document.new(source_ref: { "modified_time" => "2026-01-02T00:00:00Z" }))).to be(false)
        expect(drive_entry.unchanged?(Document.new(source_ref: { "modified_time" => "2026-01-01T00:00:00Z" }))).to be(true)
      end
    end
  end

  describe "#attributes" do
    let(:source_ref) do
      { provider: Document::DRIVE_REF_PROVIDER, drive_file_id: "f1", md5: "abc", modified_time: "2026-01-01T00:00:00Z" }
    end

    def file(mime_type) = Emails::Adapters::DriveFileFetcher::File.new(data: "%PDF-", filename: "notes.pdf", mime_type:)

    it "builds a pending Drive Document from the downloaded file" do
      expect(drive_entry.attributes(file("application/pdf"), "text", "sum")).to eq(
        title: "notes.pdf", mime_type: "application/pdf", text: "text", checksum: "sum", source: Document::DRIVE,
        source_url: "https://drive/f1", classification_status: "pending", source_ref:
      )
    end

    it "infers a generic downloaded type from the entry's name" do
      expect(drive_entry.attributes(file("application/octet-stream"), "text", "sum")).to include(mime_type: "application/pdf")
    end
  end

  describe "#relink_attributes" do
    it "points the Document at this file" do
      expect(drive_entry.relink_attributes).to eq(
        title: "notes.pdf", source_url: "https://drive/f1",
        source_ref: { provider: Document::DRIVE_REF_PROVIDER, drive_file_id: "f1", md5: "abc", modified_time: "2026-01-01T00:00:00Z" }
      )
    end
  end
end

require "rails_helper"

RSpec.describe Document::FailedFiles do
  let(:error) { StandardError.new("ocr down") }

  def record(files, key = "f1", version: "md5-1", permanent: false, error: self.error)
    files.record!(key, version:, filename: "cv.pdf", error:, permanent:)
  end

  def failure(source: "drive", key: "f1") = Document::ExtractionFailure.find_by!(source:, source_key: key)

  # The SELECTs the block runs.
  def selects(&)
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].match?(/\A\s*SELECT/i) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &)
    statements
  end

  describe "#record!" do
    subject(:files) { described_class.new("drive") }

    it "creates a row for a first failure", :aggregate_failures do
      record(files, permanent: true, error: Document::TextExtractor::Empty.new("blank"))

      expect(failure).to have_attributes(
        source: "drive", source_key: "f1", version: "md5-1", filename: "cv.pdf", permanent: true, attempts: 1,
        error_class: "Document::TextExtractor::Empty", message: "blank"
      )
    end

    it "counts the failure on the row a concurrent run inserted after the preload", :aggregate_failures do
      files # preloaded before the other run's insert
      create(:document_extraction_failure, source: "drive", source_key: "f1", version: "md5-1", attempts: 1)

      expect { record(files) }.not_to raise_error

      expect(Document::ExtractionFailure.where(source: "drive", source_key: "f1").count).to eq(1)
      expect(failure).to have_attributes(attempts: 2, error_class: "StandardError", message: "ocr down")
    end

    it "records a file with an empty name without raising", :aggregate_failures do
      expect { files.record!("f1", version: "md5-1", filename: "", error:, permanent: false) }.not_to raise_error

      expect(failure).to have_attributes(filename: "", attempts: 1)
    end

    it "increments attempts on the same version and replaces the error and permanence", :aggregate_failures do
      record(files)
      record(files, permanent: true, error: ArgumentError.new("other"))

      expect(Document::ExtractionFailure.count).to eq(1)
      expect(failure).to have_attributes(attempts: 2, permanent: true, error_class: "ArgumentError", message: "other")
    end

    it "resets attempts to 1 on a new version and replaces permanence", :aggregate_failures do
      record(files, version: "md5-1", permanent: true)
      record(files, version: "md5-2", permanent: false)

      expect(failure).to have_attributes(version: "md5-2", attempts: 1, permanent: false)
    end

    it "warns once when a transient failure reaches MAX_ATTEMPTS", :aggregate_failures do
      allow(Rails.logger).to receive(:warn)

      (Document::ExtractionFailure::MAX_ATTEMPTS - 1).times { record(files) }
      expect(Rails.logger).not_to have_received(:warn)

      record(files)
      expect(Rails.logger).to have_received(:warn).once
    end

    it "does not warn for a permanent failure" do
      allow(Rails.logger).to receive(:warn)

      record(files, permanent: true)

      expect(Rails.logger).not_to have_received(:warn)
    end

    it "makes no SELECT" do
      files # preloaded here, outside the measured block
      queries = selects do
        record(files, "a")
        record(files, "a")
        record(files, "b")
      end

      expect(queries).to be_empty
    end

    it "keeps a row recorded by an earlier run, in its source" do
      create(:document_extraction_failure, source: "drive", source_key: "f1", version: "md5-1", attempts: 2)

      record(described_class.new("drive"))

      expect(failure.attempts).to eq(3)
    end
  end

  describe "#settled?" do
    it "is true for a permanent failure of the same version, and false for another version", :aggregate_failures do
      create(:document_extraction_failure, :permanent, source_key: "f1", version: "md5-1")
      files = described_class.new("drive")

      expect(files.settled?("f1", "md5-1")).to be(true)
      expect(files.settled?("f1", "md5-2")).to be(false)
    end

    it "is false for a transient failure below MAX_ATTEMPTS and true at it", :aggregate_failures do
      create(:document_extraction_failure, source_key: "f1", version: "md5-1", attempts: 2)
      create(:document_extraction_failure, source_key: "f2", version: "md5-1", attempts: 3)
      files = described_class.new("drive")

      expect(files.settled?("f1", "md5-1")).to be(false)
      expect(files.settled?("f2", "md5-1")).to be(true)
    end

    it "is false for an unknown key" do
      expect(described_class.new("drive").settled?("nope", "md5-1")).to be(false)
    end

    it "sees a failure it recorded itself", :aggregate_failures do
      files = described_class.new("drive")
      expect(files.settled?("f1", "md5-1")).to be(false)

      record(files, permanent: true)

      expect(files.settled?("f1", "md5-1")).to be(true)
    end

    it "ignores the rows of another source" do
      create(:document_extraction_failure, :permanent, source: "email_attachment", source_key: "f1", version: "md5-1")

      expect(described_class.new("drive").settled?("f1", "md5-1")).to be(false)
    end

    it "makes no SELECT after the preload" do
      create(:document_extraction_failure, :permanent, source_key: "f1", version: "md5-1")
      files = described_class.new("drive")

      expect(selects { files.settled?("f1", "md5-1"); files.settled?("other", nil) }).to be_empty
    end
  end

  describe "#clear" do
    it "deletes a loaded row", :aggregate_failures do
      create(:document_extraction_failure, source_key: "f1")
      files = described_class.new("drive")

      files.clear("f1")

      expect(Document::ExtractionFailure.count).to eq(0)
      expect(files.settled?("f1", "md5-1")).to be(false)
    end

    it "deletes a row it recorded" do
      files = described_class.new("drive")
      record(files)

      files.clear("f1")

      expect(Document::ExtractionFailure.count).to eq(0)
    end

    it "runs no query for a key without a row" do
      files = described_class.new("drive")

      expect(selects { files.clear("nope") }).to be_empty
    end

    it "leaves the row of a key outside the narrowed preload" do
      create(:document_extraction_failure, source: "email_attachment", source_key: "k2", version: nil)
      files = described_class.new("email_attachment", [ "k1" ])

      files.clear("k2")

      expect(Document::ExtractionFailure.where(source_key: "k2")).to exist
    end
  end

  describe "preloading" do
    it "loads the rows of many keys in one query", :aggregate_failures do
      create_list(:document_extraction_failure, 3, :email_attachment)
      keys = Document::ExtractionFailure.pluck(:source_key)
      files = nil

      queries = selects { files = described_class.new("email_attachment", keys) }

      expect(queries.size).to eq(1)
      expect(keys.map { |key| files.settled?(key, nil) }).to all(be(false)) # attempts 1, transient
    end

    it "loads only the given keys" do
      create(:document_extraction_failure, :email_attachment, :permanent, source_key: "k1")
      create(:document_extraction_failure, :email_attachment, :permanent, source_key: "k2")
      files = described_class.new("email_attachment", [ "k1" ])

      expect(files.settled?("k1", nil)).to be(true)
      expect(files.settled?("k2", nil)).to be(false)
    end

    it "loads every row of the source when no keys are given" do
      create(:document_extraction_failure, :permanent, source_key: "f1")
      create(:document_extraction_failure, :permanent, source_key: "f2")
      files = described_class.new("drive")

      expect([ files.settled?("f1", "md5-1"), files.settled?("f2", "md5-1") ]).to all(be(true))
    end

    it "runs no query for an empty key list" do
      expect(selects { described_class.new("email_attachment", []) }).to be_empty
    end
  end
end

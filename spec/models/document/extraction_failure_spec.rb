require "rails_helper"

RSpec.describe Document::ExtractionFailure do
  subject(:failure) { build(:document_extraction_failure, version: "md5-1", permanent: false, attempts: 1) }

  it "has a valid factory, for each source", :aggregate_failures do
    expect(build(:document_extraction_failure)).to be_valid
    expect(build(:document_extraction_failure, :email_attachment)).to be_valid
    expect(build(:document_extraction_failure, :permanent)).to be_valid
  end

  it "is stored in document_extraction_failures" do
    expect(described_class.table_name).to eq("document_extraction_failures")
  end

  describe "validations" do
    it "requires a known source" do
      expect(build(:document_extraction_failure, source: "ftp")).not_to be_valid
    end

    it "requires a source_key and an error_class", :aggregate_failures do
      expect(build(:document_extraction_failure, source_key: nil)).not_to be_valid
      expect(build(:document_extraction_failure, error_class: nil)).not_to be_valid
    end

    # The name of a file that fails may be empty (an unnamed Drive file); recording that failure must not raise.
    it "accepts an empty filename and saves it" do
      expect(build(:document_extraction_failure, filename: "").save).to be(true)
    end

    it "rejects a nil filename at the database (NOT NULL)" do
      expect { build(:document_extraction_failure, filename: nil).save }.to raise_error(ActiveRecord::NotNullViolation)
    end
  end

  describe "#settled?" do
    it "is true for a permanent failure of the same version" do
      expect(build(:document_extraction_failure, :permanent, version: "md5-1", attempts: 1)).to be_settled("md5-1")
    end

    it "is false for a transient failure below MAX_ATTEMPTS" do
      failure.attempts = described_class::MAX_ATTEMPTS - 1

      expect(failure).not_to be_settled("md5-1")
    end

    it "is true for a transient failure at MAX_ATTEMPTS" do
      failure.attempts = described_class::MAX_ATTEMPTS

      expect(failure).to be_settled("md5-1")
    end

    it "is false for another version, even a permanent one at MAX_ATTEMPTS", :aggregate_failures do
      failure.assign_attributes(permanent: true, attempts: described_class::MAX_ATTEMPTS)

      expect(failure).not_to be_settled("md5-2")
      expect(failure).not_to be_settled(nil)
    end

    it "matches a nil version with a nil version (an email attachment)", :aggregate_failures do
      failure.assign_attributes(version: nil, permanent: true)

      expect(failure).to be_settled(nil)
      expect(failure).not_to be_settled("md5-1")
    end
  end

  it "allows MAX_ATTEMPTS of 3" do
    expect(described_class::MAX_ATTEMPTS).to eq(3)
  end

  it "is unique per source and source_key" do
    create(:document_extraction_failure, source: "drive", source_key: "f1")

    expect { create(:document_extraction_failure, source: "drive", source_key: "f1") }.to raise_error(ActiveRecord::RecordNotUnique)
  end
end

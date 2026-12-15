require "rails_helper"
require_relative "context"
require_relative "db_context"

RSpec.describe Evals::Support::DbContext do
  def context_for(name) = Evals::Support::Context.new(Rails.root.join("evals/documents", name))

  it "writes the documents with the context ids, checksum of the text and default source and type" do
    described_class.call(context_for("dedup_cv_versions"))

    documents = Document.order(:id)
    expect(documents.pluck(:id)).to eq([ 201, 202, 203 ])
    expect(documents.first).to have_attributes(
      checksum: Digest::SHA256.hexdigest(documents.first.text), source: "drive", mime_type: "application/pdf"
    )
  end

  it "seeds tags and writes only the document" do
    described_class.call(context_for("tags_misleading_filename"))

    expect(Document.pluck(:id, :title)).to eq([ [ 101, "invoice.pdf" ] ])
    expect(Tag.exists?(name: "job_application")).to be(true)
  end

  it "writes no Setting and returns the effective thresholds" do
    thresholds = described_class.call(context_for("tags_misleading_filename"))

    expect(Setting.count).to eq(0)
    expect(thresholds).to eq(tag_threshold: Tag.threshold, dedup_threshold: DocumentDuplicate.threshold)
  end

  it "writes the email with its id" do
    Dir.mktmpdir do |dir|
      Pathname(dir).join("context").mkpath
      Pathname(dir).join("context/email.json").write(
        { email: { id: 1, provider: "gmail", provider_message_id: "m-1", subject: "Hi", from_address: "a@example.com",
                   date: "2026-11-03T10:00:00Z", body: "Hello", to: "b@example.com" } }.to_json
      )
      described_class.call(Evals::Support::Context.new(dir))
    end

    expect(Email.find(1)).to have_attributes(provider_message_id: "m-1", to_address: "b@example.com")
  end
end

require "rails_helper"

RSpec.describe Document, "#embedding_parts" do
  it "is the title followed by the text" do
    document = build(:document, title: "Lease.pdf", text: "Rent is due monthly.")

    expect(document.embedding_parts).to eq([ "Lease.pdf", "Rent is due monthly." ])
  end

  it "has exactly two parts" do
    expect(build(:document).embedding_parts.size).to eq(2)
  end

  it "keeps the text untouched" do
    document = build(:document, title: "T", text: "  > quoted\n-- \nsig\n")

    expect(document.embedding_parts.last).to eq("  > quoted\n-- \nsig\n")
  end

  it "keeps an empty text in place" do
    document = build(:document, title: "T", text: "")

    expect(document.embedding_parts).to eq([ "T", "" ])
  end
end

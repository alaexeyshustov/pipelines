require "rails_helper"

RSpec.describe Embeddings::Text do
  # module_function leaves a private instance copy of each method besides the module-level one. Mutant mutates the
  # instance method (Embeddings::Text#for), so the specs exercise that copy through a host that includes the module.
  let(:host) { stub_const('EmbeddingTextHost', Class.new { include Embeddings::Text }).new }

  def text_for(record) = host.send(:for, record)

  describe ".for" do
    it "is also available on the module itself" do
      expect(described_class.for(build(:email, subject: "Hi", body: "There"))).to eq("Hi\n\nThere")
    end

    it "joins an email's subject and body" do
      email = build(:email, subject: "Interview invite", body: "See you on Monday.")
      expect(text_for(email)).to eq("Interview invite\n\nSee you on Monday.")
    end

    it "falls back to the text of the HTML body" do
      email = build(:email, subject: "Offer", body: nil, html_body: "<style>p{}</style><p>Welcome&nbsp;aboard</p><p>Start&amp;go</p>")
      expect(text_for(email)).to eq("Offer\n\nWelcome aboard\nStart&go")
    end

    it "drops quoted replies and the signature" do
      body = "Thanks, confirmed.\n> On Monday you wrote:\n> older text\n\nBest\n-- \nJane Doe\nACME Corp"
      expect(text_for(build(:email, subject: "Re: plan", body:))).to eq("Re: plan\n\nThanks, confirmed.\n\nBest")
    end

    it "joins a document's title and text" do
      document = build(:document, title: "Lease.pdf", text: "# Lease\n\nRent is due monthly.")
      expect(text_for(document)).to eq("Lease.pdf\n\n# Lease\n\nRent is due monthly.")
    end

    it "is empty for a record without any content" do
      expect(text_for(build(:email, subject: nil, body: nil, html_body: nil))).to eq("")
    end

    it "strips each part and skips blank ones" do
      parts = [ "  Subject  ", nil, "   ", "\nBody\n" ]
      record = Struct.new(:embedding_parts).new(parts)
      expect(text_for(record)).to eq("Subject\n\nBody")
    end

    it "stringifies non-string parts" do
      record = Struct.new(:embedding_parts).new([ :sym, 42 ])
      expect(text_for(record)).to eq("sym\n\n42")
    end

    it "keeps content exactly at the character budget" do
      record = Struct.new(:embedding_parts).new([ "a" * described_class::MAX_CHARS ])
      expect(text_for(record)).to eq("a" * described_class::MAX_CHARS)
    end

    it "cuts from the start of the text, not from the end" do
      record = Struct.new(:embedding_parts).new([ "a" * described_class::MAX_CHARS, "tail" ])
      expect(text_for(record)).to eq("a" * described_class::MAX_CHARS)
    end

    it "truncates long content to the character budget" do
      document = build(:document, title: "Long", text: "ä" * (described_class::MAX_CHARS * 2))
      expect(text_for(document).length).to eq(described_class::MAX_CHARS)
    end
  end
end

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

  describe ".email_body" do
    it "prefers the plain body" do
      expect(host.send(:email_body, "plain", "<p>html</p>")).to eq("plain")
    end

    it "falls back to the text of the HTML body when the plain one is blank" do
      expect(host.send(:email_body, "  ", "<p>one</p><p>two</p>")).to eq("one\ntwo")
    end

    it "is empty when both bodies are missing" do
      expect(host.send(:email_body, nil, nil)).to eq("")
    end

    it "drops quoted replies and the signature from the HTML fallback" do
      expect(host.send(:email_body, nil, "<p>keep</p><p>&gt; quoted</p><p>--</p><p>Jane</p>")).to eq("keep\n")
    end
  end

  describe ".html_to_text" do
    it "returns the visible text of the HTML" do
      expect(host.send(:html_to_text, "<script>x</script><p>a&amp;b</p>")).to eq("a&b")
    end
  end

  describe ".without_quotes_and_signature" do
    def strip(text) = host.send(:without_quotes_and_signature, text)

    it "keeps text without quotes or a signature as is" do
      expect(strip("one\ntwo\n")).to eq("one\ntwo\n")
    end

    it "drops lines that start with >" do
      expect(strip("keep\n> quoted\n>> nested\nalso\n")).to eq("keep\nalso\n")
    end

    it "keeps lines with > elsewhere than at the start" do
      expect(strip("a > b\n  > indented\n")).to eq("a > b\n  > indented\n")
    end

    it "drops everything from the '-- ' delimiter on" do
      expect(strip("body\n-- \nJane\n> late quote\n")).to eq("body\n")
    end

    it "accepts the delimiter without its trailing space" do
      expect(strip("body\n--\nJane")).to eq("body\n")
    end

    it "does not treat a line that merely starts with -- as the delimiter" do
      expect(strip("body\n-- not a signature\n---\n")).to eq("body\n-- not a signature\n---\n")
    end

    it "does not treat -- inside a line as the delimiter" do
      expect(strip("body x -- \nmore")).to eq("body x -- \nmore")
    end

    it "is empty for an empty text" do
      expect(strip("")).to eq("")
    end
  end
end

require "rails_helper"

RSpec.describe Emails::Adapters::YahooMessageParser do
  subject(:parser) { described_class.new(101, mail, "INBOX") }

  let(:mail) { Mail.new(raw) }
  let(:raw) { [ headers, "Content-Type: text/plain; charset=UTF-8", "", body ].join("\r\n") }
  let(:body) { "Hello there" }
  let(:headers) do
    [ "From: HR Team <hr@company.com>", "To: me@yahoo.com, you@yahoo.com", "Subject: Interview",
      "Date: Mon, 1 Jan 2026 12:00:00 +0000" ].join("\r\n")
  end

  describe "#to_h" do
    it "maps the message to the listing fields" do
      expect(parser.to_h).to eq(
        id: "101", provider: "yahoo", subject: "Interview", from: "hr@company.com", to: "me@yahoo.com, you@yahoo.com",
        date: mail.date.to_s, labels: [ "INBOX" ], snippet: "Hello there"
      )
    end

    it "returns the date as a string" do
      expect(parser.to_h[:date]).to be_a(String)
    end

    it "replaces bytes that are not valid UTF-8 in the subject" do
      binary = Mail.new("Subject: caf\xE9 \xFF ok\r\n\r\nx".b)

      expect(described_class.new(1, binary, "INBOX").to_h[:subject]).to eq("caf? ? ok")
    end

    it "converts the UID to a string" do
      expect(parser.to_h[:id]).to eq("101")
    end

    it "labels the message with the mailbox" do
      expect(described_class.new(1, mail, "Archive").to_h[:labels]).to eq([ "Archive" ])
    end

    it "cuts the snippet at 200 characters" do
      long = Mail.new("Content-Type: text/plain\r\n\r\n#{'x' * 250}")

      expect(described_class.new(1, long, "INBOX").to_h[:snippet]).to eq("x" * 200)
    end

    it "keeps a snippet of exactly 200 characters whole" do
      exact = Mail.new("Content-Type: text/plain\r\n\r\n#{'x' * 200}")

      expect(described_class.new(1, exact, "INBOX").to_h[:snippet]).to eq("x" * 200)
    end

    it "uses an empty snippet for a message without a body" do
      expect(described_class.new(1, Mail.new, "INBOX").to_h[:snippet]).to eq("")
    end

    context "without headers" do
      let(:headers) { "X-Other: 1" }

      it "uses placeholders" do
        expect(parser.to_h).to include(subject: "(No Subject)", from: "Unknown", to: "Unknown", date: "Unknown")
      end
    end

    it "uses a placeholder for an empty subject" do
      expect(described_class.new(1, Mail.new("Subject: \r\n\r\nx"), "INBOX").to_h[:subject]).to eq("(No Subject)")
    end

    it "decodes an encoded-word subject" do
      encoded = Mail.new("Subject: =?UTF-8?B?#{Base64.strict_encode64("Gr\u00FC\u00DFe")}?=\r\n\r\nx")

      expect(described_class.new(1, encoded, "INBOX").to_h[:subject]).to eq("Gr\u00FC\u00DFe")
    end

    it "joins several addresses with a comma" do
      expect(parser.to_h[:to]).to eq("me@yahoo.com, you@yahoo.com")
    end
  end

  describe "#to_message" do
    it "adds the decoded body to the listing fields" do
      expect(parser.to_message).to eq(parser.to_h.merge(body: "Hello there"))
    end

    it "decodes the transfer encoding of a single part for body and snippet" do
      encoded = Mail.new("Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n#{Base64.strict_encode64('plain words')}")

      expect(described_class.new(1, encoded, "INBOX").to_message).to include(body: "plain words", snippet: "plain words")
    end

    it "cuts a single part's snippet at 200 characters but keeps the whole body" do
      long = Mail.new("Content-Type: text/plain\r\n\r\n#{'y' * 250}")

      expect(described_class.new(1, long, "INBOX").to_message).to include(snippet: "y" * 200, body: "y" * 250)
    end

    context "with a multipart message" do
      let(:raw) do
        "From: a@b.c\r\nSubject: Multi\r\nContent-Type: multipart/alternative; boundary=\"b\"\r\n\r\n" \
          "--b\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\n#{numbers}\r\n--b\r\n" \
          "Content-Type: text/html; charset=UTF-8\r\n\r\n<p>html</p>\r\n--b--\r\n"
      end

      let(:numbers) { (1..90).to_a.join(",") }

      it "takes the snippet from the start of the decoded text body, not of the raw MIME" do
        message = parser.to_message

        expect(message[:body]).to eq(numbers)
        expect(message[:snippet]).to eq(numbers[0, 200])
      end
    end

    it "keeps the raw html as the snippet of a single html part, whose body is text" do
      html = Mail.new("Content-Type: text/html; charset=UTF-8\r\n\r\n<p>Hello <b>there</b></p>")

      expect(described_class.new(1, html, "INBOX").to_message).to include(snippet: "<p>Hello <b>there</b></p>", body: "Hello there")
    end

    it "returns an empty body and snippet for a message without a body" do
      expect(described_class.new(1, Mail.new("Subject: x"), "INBOX").to_message).to include(body: "", snippet: "")
    end
  end
end

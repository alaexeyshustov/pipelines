require "rails_helper"

RSpec.describe Emails::Adapters::YahooFullMessage do
  subject(:message) { described_class.new(77, 101, mail) }

  let(:mail) { Mail.new(raw) }
  let(:date_header) { "Date: Mon, 5 Jan 2026 12:30:00 +0100\r\n" }
  let(:raw) do
    "From: HR <hr@acme.com>\r\nTo: me@yahoo.com\r\nSubject: Interview\r\n#{date_header}" \
      "Content-Type: multipart/alternative; boundary=\"b\"\r\n\r\n" \
      "--b\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\nplain text\r\n--b\r\n" \
      "Content-Type: text/html; charset=UTF-8\r\n\r\n<p>html text</p>\r\n--b--\r\n"
  end

  describe "#to_h" do
    it "returns the fields an Email row needs, bodies and parsed date included" do
      expect(message.to_h).to eq(
        id: "77:101", provider: "yahoo", subject: "Interview", from: "hr@acme.com", to: "me@yahoo.com",
        date: Time.utc(2026, 1, 5, 11, 30), body: "plain text", html_body: "<p>html text</p>", source_url: nil,
        thread_id: nil, labels: [ "INBOX" ]
      )
    end

    it "composes the id from the UIDVALIDITY and the UID" do
      expect(described_class.new(5, 9, mail).to_h[:id]).to eq("5:9")
    end

    it "returns the date as a UTC time" do
      expect(message.to_h[:date]).to be_utc
    end

    it "returns nil html_body for a plain-text-only message" do
      plain = Mail.new("Date: Mon, 5 Jan 2026 12:30:00 +0000\r\nContent-Type: text/plain\r\n\r\njust text")

      expect(described_class.new(77, 101, plain).to_h).to include(body: "just text", html_body: nil)
    end

    it "uses the placeholders of the parser for missing headers" do
      bare = Mail.new("#{date_header}Content-Type: text/plain\r\n\r\nx")

      expect(described_class.new(77, 101, bare).to_h).to include(subject: "(No Subject)", from: "Unknown", to: "Unknown")
    end

    context "without a Date header" do
      let(:date_header) { "" }

      it "raises, naming the UID" do
        expect { message.to_h }.to raise_error(ArgumentError, "Message 101 has no usable date")
      end
    end
  end
end

require "rails_helper"

RSpec.describe Emails::Adapters::GmailFullMessage do
  let(:headers) do
    [ { name: "Subject", value: "Interview" }, { name: "From", value: "HR <hr@acme.com>" },
      { name: "To", value: "me@gmail.com" }, { name: "Date", value: "Mon, 5 Jan 2026 12:30:00 +0100" } ]
  end
  let(:parts) do
    [ { mimeType: "text/plain", body: { data: b64("plain text") } }, { mimeType: "text/html", body: { data: b64("<p>html text</p>") } } ]
  end
  let(:attributes) { {} }
  let(:message) do
    json = { id: "m1", threadId: "t1", labelIds: %w[INBOX], payload: { mimeType: "multipart/alternative", headers: headers, parts: parts }, **attributes }
    Google::Apis::GmailV1::Message.from_json(json.to_json)
  end

  def b64(text) = Base64.urlsafe_encode64(text)

  it "points at the Gmail web client" do
    expect(described_class::WEB_URL).to eq("https://mail.google.com/mail/u/0/#inbox/")
  end

  describe "#to_h" do
    it "returns the fields an Email row needs, bodies, link and parsed date included" do
      expect(described_class.new(message).to_h).to eq(
        id: "m1", provider: "gmail", subject: "Interview", from: "HR <hr@acme.com>", to: "me@gmail.com",
        date: Time.utc(2026, 1, 5, 11, 30), body: "plain text", html_body: "<p>html text</p>",
        source_url: "https://mail.google.com/mail/u/0/#inbox/m1", thread_id: "t1", labels: %w[INBOX]
      )
    end

    it "returns the date as a UTC time" do
      expect(described_class.new(message).to_h[:date]).to be_utc
    end

    it "returns nil html_body for a plain-text-only message" do
      parts.pop

      expect(described_class.new(message).to_h).to include(body: "plain text", html_body: nil)
    end

    it "uses the placeholders of the parser for missing headers" do
      headers.reject! { |header| %w[Subject From To].include?(header[:name]) }

      expect(described_class.new(message).to_h).to include(subject: "(No Subject)", from: "Unknown", to: "Unknown")
    end

    context "when the Date header is missing" do
      before { headers.reject! { |header| header[:name] == "Date" } }

      let(:attributes) { { internalDate: "1767614400999" } }

      it "falls back to internalDate, in whole seconds, as UTC" do
        date = described_class.new(message).to_h[:date]

        expect(date).to eq(Time.at(1_767_614_400).utc)
        expect(date).to be_utc
      end

      it "raises, naming the message, when there is no internalDate either" do
        message.internal_date = nil

        expect { described_class.new(message).to_h }.to raise_error(ArgumentError, "Message m1 has no usable date")
      end
    end

    context "when the Date header is not a valid date" do
      before { headers.find { |header| header[:name] == "Date" }[:value] = "sometime last week" }

      let(:attributes) { { internalDate: "1767614400000" } }

      it "falls back to internalDate" do
        expect(described_class.new(message).to_h[:date]).to eq(Time.at(1_767_614_400).utc)
      end

      it "raises when there is no internalDate" do
        message.internal_date = nil

        expect { described_class.new(message).to_h }.to raise_error(ArgumentError, /Message m1 has no usable date/)
      end
    end
  end
end

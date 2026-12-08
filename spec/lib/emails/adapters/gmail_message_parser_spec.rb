require "rails_helper"

RSpec.describe Emails::Adapters::GmailMessageParser do
  def header(name, value) = Google::Apis::GmailV1::MessagePartHeader.new(name: name, value: value)

  def message(headers:, **attributes)
    Google::Apis::GmailV1::Message.new(
      id: "m1", thread_id: "t1", snippet: "Hello there", label_ids: %w[INBOX UNREAD],
      payload: Google::Apis::GmailV1::MessagePart.new(headers: headers), **attributes
    )
  end

  let(:headers) do
    [ header("Subject", "Interview"), header("From", "HR <hr@acme.com>"), header("To", "me@gmail.com"),
      header("Date", "Mon, 5 Jan 2026 12:30:00 +0100") ]
  end

  describe "#to_h" do
    it "maps the message and its headers to the listing fields" do
      expect(described_class.new(message(headers: headers)).to_h).to eq(
        id: "m1", provider: "gmail", thread_id: "t1", subject: "Interview", from: "HR <hr@acme.com>", to: "me@gmail.com",
        date: "Mon, 5 Jan 2026 12:30:00 +0100", snippet: "Hello there", labels: %w[INBOX UNREAD]
      )
    end

    it "uses placeholders for missing headers" do
      expect(described_class.new(message(headers: [])).to_h).to include(
        subject: "(No Subject)", from: "Unknown", to: "Unknown", date: "Unknown"
      )
    end

    it "uses placeholders for each header separately" do
      only_subject = described_class.new(message(headers: [ header("Subject", "Hi") ])).to_h
      only_from = described_class.new(message(headers: [ header("From", "a@b.c") ])).to_h
      only_to = described_class.new(message(headers: [ header("To", "a@b.c") ])).to_h
      only_date = described_class.new(message(headers: [ header("Date", "today") ])).to_h

      expect([ only_subject, only_from, only_to, only_date ].map { |h| h.values_at(:subject, :from, :to, :date) }).to eq([
        [ "Hi", "Unknown", "Unknown", "Unknown" ],
        [ "(No Subject)", "a@b.c", "Unknown", "Unknown" ],
        [ "(No Subject)", "Unknown", "a@b.c", "Unknown" ],
        [ "(No Subject)", "Unknown", "Unknown", "today" ]
      ])
    end

    it "uses the placeholder for a header without a value" do
      expect(described_class.new(message(headers: [ header("Subject", nil) ])).to_h).to include(subject: "(No Subject)")
    end

    it "matches header names exactly" do
      lowercase = [ header("subject", "lower"), header("X-From", "x@y.z") ]

      expect(described_class.new(message(headers: lowercase)).to_h).to include(subject: "(No Subject)", from: "Unknown")
    end

    it "takes the first header of a name" do
      repeated = [ header("Subject", "first"), header("Subject", "second") ]

      expect(described_class.new(message(headers: repeated)).to_h).to include(subject: "first")
    end

    it "defaults the labels to an empty list" do
      expect(described_class.new(message(headers: headers, label_ids: nil)).to_h).to include(labels: [])
    end

    it "keeps a missing thread id and snippet as nil" do
      expect(described_class.new(message(headers: headers, thread_id: nil, snippet: nil)).to_h).to include(thread_id: nil, snippet: nil)
    end
  end
end

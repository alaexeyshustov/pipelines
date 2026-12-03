require "rails_helper"

RSpec.describe Emails::Adapters::ImapInboxReader do
  include ImapResponseHelpers

  subject(:reader) { described_class.new(session) }

  let(:session) { Emails::Adapters::ImapSession.new(host: "imap.mail.yahoo.com", port: 993, username: "me@yahoo.com", password: "secret") }
  let(:imap) { Net::IMAP.allocate }

  before do
    allow(Net::IMAP).to receive(:new).and_return(imap)
    allow(imap).to receive_messages(login: nil, select: nil)
    allow(session).to receive(:with_lock).and_call_original
  end

  it "reads the INBOX" do
    expect(described_class::MAILBOX).to eq("INBOX")
  end

  describe ".split_message_id" do
    it "splits a <uid_validity>:<uid> id into integers" do
      expect(described_class.split_message_id("77:101")).to eq([ 77, 101 ])
    end

    it "reads a legacy bare UID as an unknown validity" do
      expect(described_class.split_message_id("101")).to eq([ nil, 101 ])
    end

    it "accepts an integer id" do
      expect(described_class.split_message_id(101)).to eq([ nil, 101 ])
    end

    it "splits only at the first colon" do
      expect(described_class.split_message_id("1:2:3")).to eq([ 1, 2 ])
    end

    it "reads a non-numeric UID as 0" do
      expect(described_class.split_message_id("77:abc")).to eq([ 77, 0 ])
    end

    it "reads a non-numeric validity as 0" do
      expect(described_class.split_message_id("abc:5")).to eq([ 0, 5 ])
    end

    it "reads an empty id as UID 0 without validity" do
      expect(described_class.split_message_id("")).to eq([ nil, 0 ])
    end
  end

  describe "#uid_validity" do
    before { allow(imap).to receive(:status).with("INBOX", [ "UIDVALIDITY" ]).and_return({ "UIDVALIDITY" => "1700000001" }) }

    it "returns the INBOX UIDVALIDITY as an integer" do
      expect(reader.uid_validity).to eq(1_700_000_001)
    end

    it "reads it under the session lock" do
      reader.uid_validity

      expect(session).to have_received(:with_lock).once
    end
  end

  describe "#status" do
    before { allow(imap).to receive(:status).with("INBOX", %w[UIDVALIDITY UIDNEXT]).and_return({ "UIDVALIDITY" => 77, "UIDNEXT" => 31 }) }

    it "returns UIDVALIDITY and the highest UID (UIDNEXT - 1) from one STATUS call" do
      expect(reader.status).to eq(described_class::Status.new(uid_validity: 77, last_uid: 30))
      expect(imap).to have_received(:status).once
    end

    it "converts string values to integers" do
      allow(imap).to receive(:status).and_return({ "UIDVALIDITY" => "77", "UIDNEXT" => "31" })

      expect(reader.status).to have_attributes(uid_validity: 77, last_uid: 30)
    end

    it "reports 0 as the highest UID of an empty mailbox" do
      allow(imap).to receive(:status).and_return({ "UIDVALIDITY" => 77, "UIDNEXT" => 1 })

      expect(reader.status.last_uid).to eq(0)
    end

    it "reads it under the session lock" do
      reader.status

      expect(session).to have_received(:with_lock).once
    end

    it "raises when the server leaves out a value" do
      allow(imap).to receive(:status).and_return({ "UIDVALIDITY" => 77 })

      expect { reader.status }.to raise_error(KeyError)
    end
  end

  describe "#uids_after" do
    it "selects INBOX, searches from last_uid + 1 and returns the newer UIDs ascending" do
      allow(imap).to receive(:uid_search).and_return([ 12, 11 ])

      expect(reader.uids_after(10)).to eq([ 11, 12 ])
      expect(imap).to have_received(:select).with("INBOX")
      expect(imap).to have_received(:uid_search).with([ "UID", "11:*" ])
    end

    it "drops the echo of the last message that IMAP returns when nothing is newer" do
      allow(imap).to receive(:uid_search).and_return([ 10 ])

      expect(reader.uids_after(10)).to eq([])
    end

    it "drops every UID at or below last_uid" do
      allow(imap).to receive(:uid_search).and_return([ 9, 10, 11 ])

      expect(reader.uids_after(10)).to eq([ 11 ])
    end

    it "searches under the session lock, once" do
      allow(imap).to receive(:uid_search).and_return([])
      reader.uids_after(10)

      expect(session).to have_received(:with_lock).once
    end
  end

  describe "#uids_since" do
    before { allow(imap).to receive(:uid_search).and_return([ 5, 3 ]) }

    it "returns the UIDs of INBOX messages on or after the day, ascending" do
      expect(reader.uids_since(Time.utc(2026, 1, 1, 13))).to eq([ 3, 5 ])
      expect(imap).to have_received(:select).with("INBOX")
      expect(imap).to have_received(:uid_search).with([ "SINCE", "01-Jan-2026" ])
    end

    it "adds BEFORE from the day of the upper bound" do
      reader.uids_since(Time.utc(2026, 1, 1), before: Time.utc(2026, 1, 11, 9))

      expect(imap).to have_received(:uid_search).with([ "SINCE", "01-Jan-2026", "BEFORE", "11-Jan-2026" ])
    end

    it "accepts dates" do
      reader.uids_since(Date.new(2026, 1, 1), before: Date.new(2026, 1, 11))

      expect(imap).to have_received(:uid_search).with([ "SINCE", "01-Jan-2026", "BEFORE", "11-Jan-2026" ])
    end
  end

  describe "#mail" do
    let(:message) { imap_fixture("alternative") }
    let!(:calls) { stub_imap_message(imap, message, uid: 101) }

    it "returns the message of the UID, rebuilt from its text parts" do
      mail = reader.mail(101)

      expect(mail).to have_attributes(subject: "Interview invitation", from: [ "hr@company.com" ])
      expect(Emails::Adapters::ImapBodyParser.new(mail).body).to start_with("Dear candidate,")
    end

    it "reads from INBOX" do
      reader.mail(101)

      expect(imap).to have_received(:select).with("INBOX")
    end

    it "returns nil when the UID does not exist" do
      expect(reader.mail(999)).to be_nil
    end

    it "never fetches RFC822" do
      reader.mail(101)

      expect(calls.flatten).not_to include("RFC822")
    end
  end

  describe "connection handling" do
    it "reuses one selected mailbox across calls" do
      allow(imap).to receive(:uid_search).and_return([])
      reader.uids_after(1)
      reader.uids_since(Time.utc(2026, 1, 1))

      expect(imap).to have_received(:select).once
    end
  end
end

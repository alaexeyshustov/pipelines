require "rails_helper"

RSpec.describe Emails, ".inbox_message_ids_after" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the lower bound and the before keyword" do
    adapter = stub_gmail_adapter(inbox_message_ids_after: %w[a b])
    from = Time.utc(2026, 1, 1)
    before = Time.utc(2026, 2, 1)

    expect(described_class.inbox_message_ids_after("gmail", from, before:)).to eq(%w[a b])
    expect(adapter).to have_received(:inbox_message_ids_after).with(from, before:)
  end

  it "defaults before to nil" do
    adapter = stub_gmail_adapter(inbox_message_ids_after: [])
    from = Time.utc(2026, 1, 1)

    described_class.inbox_message_ids_after("gmail", from)

    expect(adapter).to have_received(:inbox_message_ids_after).with(from, before: nil)
  end
end

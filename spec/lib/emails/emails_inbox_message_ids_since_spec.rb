require "rails_helper"

RSpec.describe Emails, ".inbox_message_ids_since" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the history id to the adapter" do
    adapter = stub_gmail_adapter(inbox_message_ids_since: %w[x])

    expect(described_class.inbox_message_ids_since("gmail", "42")).to eq(%w[x])
    expect(adapter).to have_received(:inbox_message_ids_since).with("42")
  end
end

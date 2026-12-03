require "rails_helper"

RSpec.describe Emails, ".fetch_message" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the message id to the adapter" do
    adapter = stub_gmail_adapter(fetch_message: adapter_message("m1"))

    expect(described_class.fetch_message("gmail", "m1")).to eq(adapter_message("m1"))
    expect(adapter).to have_received(:fetch_message).with("m1")
  end
end

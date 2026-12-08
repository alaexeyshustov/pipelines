require "rails_helper"

RSpec.describe Emails, ".create_label" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the label name by keyword" do
    adapter = stub_gmail_adapter
    allow(adapter).to receive(:create_label).with(name: "Jobs").and_return(id: "L1", name: "Jobs")

    expect(described_class.create_label("gmail", name: "Jobs")).to eq(id: "L1", name: "Jobs")
  end
end

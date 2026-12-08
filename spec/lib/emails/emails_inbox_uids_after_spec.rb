require "rails_helper"

RSpec.describe Emails, ".inbox_uids_after" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the last uid to the adapter" do
    adapter = stub_yahoo_adapter(inbox_uids_after: [ 21, 22 ])

    expect(described_class.inbox_uids_after("yahoo", 20)).to eq([ 21, 22 ])
    expect(adapter).to have_received(:inbox_uids_after).with(20)
  end
end

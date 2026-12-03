require "rails_helper"

RSpec.describe Emails, ".inbox_uids_since" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the lower bound and the before keyword" do
    adapter = stub_yahoo_adapter(inbox_uids_since: [ 3 ])
    from = Time.utc(2026, 1, 1)
    before = Time.utc(2026, 2, 1)

    expect(described_class.inbox_uids_since("yahoo", from, before:)).to eq([ 3 ])
    expect(adapter).to have_received(:inbox_uids_since).with(from, before:)
  end

  it "defaults before to nil" do
    adapter = stub_yahoo_adapter(inbox_uids_since: [])
    from = Time.utc(2026, 1, 1)

    described_class.inbox_uids_since("yahoo", from)

    expect(adapter).to have_received(:inbox_uids_since).with(from, before: nil)
  end
end

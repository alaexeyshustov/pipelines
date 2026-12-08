require "rails_helper"

RSpec.describe Emails, ".inbox_status" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "delegates to the named provider's adapter" do
    stub_yahoo_adapter(uid_validity: 5, last_uid: 9)

    expect(described_class.inbox_status("yahoo")).to have_attributes(uid_validity: 5, last_uid: 9)
  end
end

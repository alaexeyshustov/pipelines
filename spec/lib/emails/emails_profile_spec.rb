require "rails_helper"

RSpec.describe Emails, ".profile" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "delegates to the named provider's adapter" do
    stub_gmail_adapter(history_id: "9")

    expect(described_class.profile("gmail")).to eq(email_address: EmailAdapterHelpers::GMAIL_ACCOUNT, history_id: "9")
  end
end

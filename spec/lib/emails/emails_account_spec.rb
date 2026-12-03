require "rails_helper"

RSpec.describe Emails, ".account" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "delegates to the named provider's adapter" do
    stub_gmail_adapter(account: "g@gmail.com")
    stub_yahoo_adapter

    expect(described_class.account("gmail")).to eq("g@gmail.com")
    expect(described_class.account("yahoo")).to eq(EmailAdapterHelpers::YAHOO_ACCOUNT)
  end

  it "raises for an unknown provider" do
    expect { described_class.account("aol") }
      .to raise_error(Emails::ProviderRegistry::UnknownProviderError, /Unknown provider 'aol'/)
  end
end

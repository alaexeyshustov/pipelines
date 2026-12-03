require "rails_helper"

RSpec.describe Emails, ".fetch" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "returns the registered adapter for the provider, symbol or string" do
    adapter = stub_gmail_adapter

    expect(described_class.send(:fetch, "gmail")).to be(adapter)
    expect(described_class.send(:fetch, :gmail)).to be(adapter)
  end

  it "is private" do
    expect(described_class).not_to respond_to(:fetch)
  end

  it "raises for an unknown provider" do
    expect { described_class.send(:fetch, "aol") }.to raise_error(Emails::ProviderRegistry::UnknownProviderError)
  end
end

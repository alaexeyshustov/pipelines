require "rails_helper"

RSpec.describe Emails, ".registry" do
  before { described_class.instance_variable_set(:@provider_registry, nil) }

  after { described_class.configure }

  it "is private" do
    expect(described_class).not_to respond_to(:registry)
  end

  it "is a ProviderRegistry that knows the built-in providers" do
    registry = described_class.send(:registry)

    expect(registry).to be_a(Emails::ProviderRegistry)
    expect { registry.fetch("aol") }.to raise_error(Emails::ProviderRegistry::UnknownProviderError, /gmail, yahoo/)
  end

  it "memoizes the registry between calls" do
    first = described_class.send(:registry)

    expect(described_class.send(:registry)).to be(first)
  end

  it "is replaced by configure" do
    old = described_class.send(:registry)
    described_class.configure

    expect(described_class.send(:registry)).not_to be(old)
  end
end

require "rails_helper"

RSpec.describe Orchestration::InvalidModelOutputError do
  subject(:error) { described_class.new("Invalid model output", raw_content: "not json") }

  it "is a StandardError" do
    expect(described_class.superclass).to eq(StandardError)
  end

  it "carries the message" do
    expect(error.message).to eq("Invalid model output")
  end

  it "keeps the raw model content" do
    expect(error.raw_content).to eq("not json")
  end

  it "keeps non-string raw content as is" do
    parsed = [ 1, 2 ]

    expect(described_class.new("x", raw_content: parsed).raw_content).to be(parsed)
  end

  it "requires the raw_content keyword" do
    expect { described_class.new("x") }.to raise_error(ArgumentError, /raw_content/)
  end

  it "requires a message" do
    expect { described_class.new(raw_content: "x") }.to raise_error(ArgumentError)
  end

  it "can be raised and rescued with its content" do
    expect { raise error }.to raise_error(described_class) { |raised| expect(raised.raw_content).to eq("not json") }
  end

  it "exposes no writer for raw_content" do
    expect(error).not_to respond_to(:raw_content=)
  end
end

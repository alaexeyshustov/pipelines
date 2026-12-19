require "rails_helper"

RSpec.describe Evaluation::ContentKey do
  let(:input) { { "emails" => [ { "id" => "m1", "subject" => "Hi" } ] } }
  let(:calls) { [ { "name" => "search", "arguments" => { "q" => "x" } } ] }

  describe ".canonical" do
    it "stringifies keys and sorts hash keys deeply, keeping array order" do
      value = { b: [ { z: 1, a: 2 }, 3 ], a: nil }

      expect(described_class.canonical(value)).to eq({ "a" => nil, "b" => [ { "a" => 2, "z" => 1 }, 3 ] })
      expect(described_class.canonical(value).keys).to eq(%w[a b])
      expect(described_class.canonical(value)["b"].first.keys).to eq(%w[a z])
    end
  end

  describe ".call" do
    it "returns 64 lowercase hex characters" do
      expect(described_class.call(input:, expected_tool_calls: calls)).to match(/\A\h{64}\z/).and eq(
        described_class.call(input:, expected_tool_calls: calls).downcase
      )
    end

    it "pins the digest of a fixed input" do
      expect(described_class.call(input:, expected_tool_calls: calls))
        .to eq("fcf7a435f5ab6501f51588bc26536d6f4a3bcc020d927942f1d00bb293d99a4a")
    end

    it "ignores hash key order" do
      shuffled = { "emails" => [ { "subject" => "Hi", "id" => "m1" } ] }
      shuffled_calls = [ { "arguments" => { "q" => "x" }, "name" => "search" } ]

      expect(described_class.call(input: shuffled, expected_tool_calls: shuffled_calls))
        .to eq(described_class.call(input:, expected_tool_calls: calls))
    end

    it "treats symbol and string keys alike" do
      symbolized = { emails: [ { id: "m1", subject: "Hi" } ] }
      symbolized_calls = [ { name: "search", arguments: { q: "x" } } ]

      expect(described_class.call(input: symbolized, expected_tool_calls: symbolized_calls))
        .to eq(described_class.call(input:, expected_tool_calls: calls))
    end

    it "treats nil expected_tool_calls as an empty list" do
      expect(described_class.call(input:, expected_tool_calls: nil))
        .to eq(described_class.call(input:, expected_tool_calls: []))
    end

    it "changes when the input changes" do
      other = { "emails" => [ { "id" => "m2", "subject" => "Hi" } ] }

      expect(described_class.call(input: other, expected_tool_calls: calls))
        .not_to eq(described_class.call(input:, expected_tool_calls: calls))
    end

    it "changes when the expected calls change" do
      expect(described_class.call(input:, expected_tool_calls: calls))
        .not_to eq(described_class.call(input:, expected_tool_calls: []))
    end

    it "changes when array order changes" do
      first = { "ids" => %w[a b] }
      second = { "ids" => %w[b a] }

      expect(described_class.call(input: first, expected_tool_calls: nil))
        .not_to eq(described_class.call(input: second, expected_tool_calls: nil))
    end

    it "collapses string and symbol keys that stringify alike, the last one winning" do
      expect(described_class.canonical({ a: 1, "a" => 2 })).to eq({ "a" => 2 })
      expect(described_class.call(input: { a: 1, "a" => 2 }, expected_tool_calls: nil))
        .to eq(described_class.call(input: { "a" => 2 }, expected_tool_calls: nil))
    end

    it "tells Integer 1 from Float 1.0" do
      expect(described_class.call(input: { "n" => 1 }, expected_tool_calls: nil))
        .not_to eq(described_class.call(input: { "n" => 1.0 }, expected_tool_calls: nil))
    end

    it "tells NFC from NFD spellings of the same text" do
      nfc = "é".unicode_normalize(:nfc)
      nfd = "é"

      expect(described_class.call(input: { "s" => nfc }, expected_tool_calls: nil))
        .not_to eq(described_class.call(input: { "s" => nfd }, expected_tool_calls: nil))
    end
  end
end

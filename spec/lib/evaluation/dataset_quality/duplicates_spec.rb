require "rails_helper"

RSpec.describe Evaluation::DatasetQuality::Duplicates do
  let(:input) { { "email" => "a" } }
  let(:calls) { [ { "name" => "search", "arguments" => { "q" => "x" } } ] }

  def sample(id, input: self.input, calls: nil, run: nil)
    { id:, input:, expected_tool_calls: calls, source_run_id: run }
  end

  # samples: [{id:, input:, expected_tool_calls:, source_run_id:}]
  # others: [{dataset_id:, sample_id:, input:}] of the agent's other datasets (active rows), or nil without an agent.
  def check(samples, others: nil) = described_class.call(samples:, others:)

  describe ".call" do
    it "returns empty findings for distinct samples" do
      result = check([ sample(1), sample(2, input: { "email" => "b" }) ], others: [])

      expect(result).to eq(exact: [], conflicting: [], cross_dataset: [])
    end

    it "groups samples with the same input and tool calls as exact" do
      result = check([ sample(1, calls:), sample(2, calls:), sample(3) ])

      expect(result[:exact]).to eq([ { sample_ids: [ 1, 2 ] } ])
    end

    it "ignores key order and key type when comparing" do
      result = check([ sample(1, input: { "b" => 1, "a" => 2 }), sample(2, input: { a: 2, b: 1 }) ])

      expect(result[:exact]).to eq([ { sample_ids: [ 1, 2 ] } ])
    end

    it "uses the input-only key for seeded samples, so differing tool calls still match exactly" do
      result = check([ sample(1, calls:, run: 10), sample(2, run: 11) ])

      expect(result[:exact]).to eq([ { sample_ids: [ 1, 2 ] } ])
    end

    it "does not match a seeded sample with a full-key sample that has other tool calls" do
      result = check([ sample(1, run: 10), sample(2, calls:) ])

      expect(result[:exact]).to eq([])
    end

    it "reports the same input with different tool calls as conflicting" do
      result = check([ sample(1, calls:), sample(2) ])

      expect(result).to include(exact: [], conflicting: [ { sample_ids: [ 1, 2 ] } ])
    end

    it "does not report identical samples as conflicting" do
      expect(check([ sample(1, calls:), sample(2, calls:) ])[:conflicting]).to eq([])
    end

    it "excludes source_run_id samples from conflicting" do
      result = check([ sample(1, calls:, run: 10), sample(2) ])

      expect(result[:conflicting]).to eq([])
    end

    it "lists other datasets' matches on the input-only key for every sample" do
      others = [ { dataset_id: 7, sample_id: 70, input: { "email" => "a" } }, { dataset_id: 8, sample_id: 80, input: { "email" => "z" } } ]

      result = check([ sample(1, calls:), sample(2, input: { "email" => "q" }) ], others:)

      expect(result[:cross_dataset]).to eq([ { sample_id: 1, other: [ { dataset_id: 7, sample_id: 70 } ] } ])
    end

    it "returns cross_dataset nil when others is nil" do
      expect(check([ sample(1) ], others: nil)[:cross_dataset]).to be_nil
    end
  end
end

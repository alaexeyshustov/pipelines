require "rails_helper"

RSpec.describe Evaluation::DatasetCases do
  let(:dataset) { create(:evaluation_dataset) }
  let!(:first_sample) do
    create(:evaluation_dataset_sample, dataset: dataset, input: { "emails" => [ { "id" => "1" } ] },
                                       expected_tool_calls: [ { "tool_name" => "read_rows" } ])
  end
  let!(:second_sample) { create(:evaluation_dataset_sample, dataset: dataset, input: { "q" => "x" }, expected_tool_calls: nil) }

  describe ".case_for" do
    subject(:test_case) do
      described_class.case_for(id: 7, input: { "q" => "x" }, expected_tool_calls: [ { "tool_name" => "read_rows" } ])
    end

    it "returns a native case named after the id" do
      expect(test_case).to be_a(RubyLLM::Evaluation::Case)
      expect(test_case.name).to eq("sample-7")
    end

    it "passes the input as inputs and carries expected tool calls in metadata" do
      expect(test_case.inputs).to eq("q" => "x")
      expect(test_case.metadata[:expected_tool_calls]).to eq([ { "tool_name" => "read_rows" } ])
    end

    it "does not supply an expected output" do
      expect(test_case.expected_output?).to be(false)
    end

    it "defaults nil expected tool calls to an empty array" do
      built = described_class.case_for(id: 8, input: { "q" => "y" }, expected_tool_calls: nil)

      expect(built.metadata[:expected_tool_calls]).to eq([])
    end
  end

  describe ".for_sample" do
    subject(:test_case) { described_class.for_sample(first_sample) }

    it "returns a native case" do
      expect(test_case).to be_a(RubyLLM::Evaluation::Case)
    end

    it "names the case after the sample id" do
      expect(test_case.name).to eq("sample-#{first_sample.id}")
    end

    it "passes the sample input as inputs" do
      expect(test_case.inputs).to eq("emails" => [ { "id" => "1" } ])
    end

    it "carries expected tool calls in metadata" do
      expect(test_case.metadata[:expected_tool_calls]).to eq([ { "tool_name" => "read_rows" } ])
    end

    it "does not supply an expected output" do
      expect(test_case.expected_output?).to be(false)
    end

    it "delegates to case_for with the sample's id, input and expected tool calls" do
      allow(described_class).to receive(:case_for).and_call_original

      described_class.for_sample(first_sample)

      expect(described_class).to have_received(:case_for)
        .with(id: first_sample.id, input: first_sample.input, expected_tool_calls: first_sample.expected_tool_calls)
    end

    it "defaults missing expected tool calls to an empty array" do
      expect(described_class.for_sample(second_sample).metadata[:expected_tool_calls]).to eq([])
    end
  end

  describe ".call" do
    it "returns one case per sample with unique names, in id order" do
      names = described_class.call(dataset: dataset).map(&:name)
      expect(names).to eq([ "sample-#{first_sample.id}", "sample-#{second_sample.id}" ])
    end

    it "skips retired samples" do
      retired = create(:evaluation_dataset_sample, dataset: dataset, input: { "q" => "old" }, retired_at: Time.current)

      names = described_class.call(dataset: dataset).map(&:name)

      expect(names).not_to include("sample-#{retired.id}")
      expect(names.size).to eq(2)
    end

    it "returns an empty array for an empty dataset" do
      expect(described_class.call(dataset: create(:evaluation_dataset, name: "empty"))).to eq([])
    end
  end
end

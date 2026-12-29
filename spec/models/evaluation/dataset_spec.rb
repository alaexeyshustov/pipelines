require "rails_helper"

RSpec.describe Evaluation::Dataset do
  describe ".for_agent" do
    let!(:agent_dataset)  { create(:evaluation_dataset, agent_name: "Emails::ClassifyAgent") }
    let!(:other_dataset)  { create(:evaluation_dataset, agent_name: "Emails::OtherAgent") }
    let!(:unnamed_dataset) { create(:evaluation_dataset, agent_name: nil) }

    it "returns datasets matching the given agent name" do
      expect(described_class.for_agent("Emails::ClassifyAgent")).to include(agent_dataset)
    end

    it "excludes datasets with a different agent name" do
      expect(described_class.for_agent("Emails::ClassifyAgent")).not_to include(other_dataset)
    end

    it "excludes datasets with no agent name" do
      expect(described_class.for_agent("Emails::ClassifyAgent")).not_to include(unnamed_dataset)
    end
  end

  describe ".with_record_counts" do
    before do
      create(:evaluation_dataset, name: "Alpha")
      dataset_b = create(:evaluation_dataset, name: "Bravo")
      dataset_c = create(:evaluation_dataset, name: "Charlie")
      create_list(:evaluation_dataset_sample, 3, dataset: dataset_c)
      create(:evaluation_dataset_sample, dataset: dataset_b)
    end

    it "returns the exact record_count per dataset" do
      counts = described_class.with_record_counts.to_h { |d| [ d.name, d.record_count.to_i ] }
      expect(counts).to eq("Alpha" => 0, "Bravo" => 1, "Charlie" => 3)
    end

    it "orders datasets by name" do
      expect(described_class.with_record_counts.map(&:name)).to eq(%w[Alpha Bravo Charlie])
    end
  end

  describe ".with_record_counts and retired samples" do
    let!(:dataset) { create(:evaluation_dataset, name: "Mixed") }
    let!(:all_retired) { create(:evaluation_dataset, name: "All retired") }

    before do
      create_list(:evaluation_dataset_sample, 2, dataset: dataset)
      create(:evaluation_dataset_sample, dataset: dataset, retired_at: Time.current)
      create(:evaluation_dataset_sample, dataset: all_retired, retired_at: Time.current)
    end

    it "counts only active samples" do
      counts = described_class.with_record_counts.to_h { |d| [ d.name, d.record_count.to_i ] }
      expect(counts).to include("Mixed" => 2)
    end

    it "still lists a dataset whose samples are all retired, with a zero count" do
      counts = described_class.with_record_counts.to_h { |d| [ d.name, d.record_count.to_i ] }
      expect(counts).to include("All retired" => 0)
    end
  end

  describe "source" do
    it "defaults to db" do
      expect(described_class.new).to be_source_db
    end

    it "can be file" do
      expect(build(:evaluation_dataset, source: "file")).to be_source_file
    end

    it "rejects an unknown source" do
      expect { build(:evaluation_dataset, source: "ftp") }.to raise_error(ArgumentError)
    end
  end

  describe "source_path" do
    it "allows nil, also on several datasets" do
      create(:evaluation_dataset, source_path: nil)
      expect(build(:evaluation_dataset, source_path: nil)).to be_valid
    end

    it "accepts <agent slug>/<name slug>.jsonl" do
      expect(build(:evaluation_dataset, source: "file", source_path: "classify_agent/classifier-basics_2.jsonl")).to be_valid
    end

    [ "../classify_agent/a.jsonl", "classify_agent/../a.jsonl", "a/b/c.jsonl", "/abs/a.jsonl", "Classify/a.jsonl",
      "classify_agent/a.json", "classify_agent/A.jsonl", "classify_agent/a b.jsonl", "a.jsonl", "classify_agent/a.jsonl\n" ].each do |path|
      it "rejects #{path.inspect}" do
        dataset = build(:evaluation_dataset, source: "file", source_path: path)

        expect(dataset).not_to be_valid
        expect(dataset.errors[:source_path]).to be_present
      end
    end

    it "is unique" do
      create(:evaluation_dataset, source: "file", source_path: "classify_agent/a.jsonl")

      expect { create(:evaluation_dataset, source: "file", source_path: "classify_agent/a.jsonl") }
        .to raise_error(ActiveRecord::ActiveRecordError)
    end
  end

  describe "name length" do
    it "accepts a 255 character name" do
      expect(build(:evaluation_dataset, name: "a" * 255)).to be_valid
    end

    it "rejects a name longer than 255 characters" do
      dataset = build(:evaluation_dataset, name: "a" * 256)

      expect(dataset).not_to be_valid
      expect(dataset.errors[:name]).to be_present
    end
  end
end

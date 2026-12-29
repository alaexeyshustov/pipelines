require "rails_helper"

RSpec.describe Evaluation::DatasetSample do
  describe "validations" do
    it "is valid with required attributes" do
      sample = build(:evaluation_dataset_sample)
      expect(sample).to be_valid
    end

    it "requires dataset" do
      sample = build(:evaluation_dataset_sample, dataset: nil)
      expect(sample).not_to be_valid
      expect(sample.errors[:dataset]).to be_present
    end

    it "requires input" do
      sample = build(:evaluation_dataset_sample, input: nil)
      expect(sample).not_to be_valid
      expect(sample.errors[:input]).to be_present
    end

    it "allows nil expected_tool_calls" do
      sample = build(:evaluation_dataset_sample, expected_tool_calls: nil)
      expect(sample).to be_valid
    end
  end

  describe "retirement" do
    let(:dataset) { create(:evaluation_dataset) }
    let!(:active_sample) { create(:evaluation_dataset_sample, dataset: dataset) }
    let!(:retired_sample) { create(:evaluation_dataset_sample, dataset: dataset, retired_at: 1.day.ago) }

    it "active returns samples without retired_at" do
      expect(dataset.dataset_samples.active).to contain_exactly(active_sample)
    end

    it "retired returns samples with retired_at" do
      expect(dataset.dataset_samples.retired).to contain_exactly(retired_sample)
    end

    it "retired? reflects retired_at" do
      expect([ active_sample.retired?, retired_sample.retired? ]).to eq([ false, true ])
    end
  end

  describe "content_key" do
    let(:dataset) { create(:evaluation_dataset) }

    it "is unique per dataset" do
      create(:evaluation_dataset_sample, dataset: dataset, content_key: "abc")

      expect { create(:evaluation_dataset_sample, dataset: dataset, content_key: "abc") }
        .to raise_error(ActiveRecord::ActiveRecordError)
    end

    it "is unique against retired rows too" do
      create(:evaluation_dataset_sample, dataset: dataset, content_key: "abc", retired_at: Time.current)

      expect { create(:evaluation_dataset_sample, dataset: dataset, content_key: "abc") }
        .to raise_error(ActiveRecord::ActiveRecordError)
    end

    it "may repeat across datasets" do
      create(:evaluation_dataset_sample, dataset: dataset, content_key: "abc")

      expect(build(:evaluation_dataset_sample, dataset: create(:evaluation_dataset), content_key: "abc")).to be_valid
    end

    it "allows several nil keys in one dataset" do
      create(:evaluation_dataset_sample, dataset: dataset, content_key: nil)

      expect { create(:evaluation_dataset_sample, dataset: dataset, content_key: nil) }.not_to raise_error
    end
  end

  describe "associations" do
    it "has many samples" do
      dataset_sample = create(:evaluation_dataset_sample)
      experiment = create(:evaluation_experiment, dataset: dataset_sample.dataset)
      prompt = create(:orchestration_prompt)
      create(:evaluation_sample, dataset_sample: dataset_sample, experiment: experiment, prompt: prompt)
      expect(dataset_sample.samples.count).to eq(1)
    end
  end
end

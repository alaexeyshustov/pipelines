require "rails_helper"

RSpec.describe Evaluation::DatasetQualityJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:dataset) { create(:evaluation_dataset, agent_name: nil) }
  let(:report) do
    Evaluation::DatasetQuality::Report.new(
      dataset_id: dataset.id, sample_count: 1, validity: { "valid" => 1 }, duplicates: [], discrimination: { "rate" => 0.5 },
      near_duplicates: { "status" => "ok", "pairs" => [] }, diversity: { "status" => "insufficient" }, realism: { "status" => "no_production" },
      coverage: { "status" => "ok", "hints" => [ { "hint" => "spam", "covered" => false, "sample_ids" => [] } ], "uncovered" => [ "spam" ] },
      agreement: { "status" => "ok", "shared_variants" => 3, "pairs" => 3, "agreeing_pairs" => 2, "ties" => 0, "agreement" => 0.67 }
    )
  end

  before do
    create(:evaluation_dataset_sample, dataset: dataset)
    allow(Evaluation::DatasetQuality).to receive(:call).and_return(report)
  end

  describe "#perform" do
    it "computes the report for the dataset" do
      described_class.perform_now(dataset.id)
      expect(Evaluation::DatasetQuality).to have_received(:call).with(dataset: dataset, semantic: true)
    end

    it "stores the report as JSON with a version" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_report).to eq(JSON.parse(report.to_h.merge(version: 1).to_json))
    end

    it "stores the semantic sections" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_report).to include("near_duplicates" => { "status" => "ok", "pairs" => [] },
                                                       "realism" => { "status" => "no_production" })
    end

    it "stores the coverage section" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_report["coverage"]).to eq(
        "status" => "ok", "hints" => [ { "hint" => "spam", "covered" => false, "sample_ids" => [] } ], "uncovered" => [ "spam" ]
      )
    end

    it "stores the agreement section" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_report["agreement"]).to eq(
        "status" => "ok", "shared_variants" => 3, "pairs" => 3, "agreeing_pairs" => 2, "ties" => 0, "agreement" => 0.67
      )
    end

    it "stores a top-level version of 1" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_report["version"]).to eq(1)
    end

    it "stamps the compute time" do
      freeze_time do
        described_class.perform_now(dataset.id)
        expect(dataset.reload.quality_computed_at).to eq(Time.current)
      end
    end

    it "stores the samples digest" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_samples_digest).to eq(dataset.samples_digest)
    end

    it "persists all three columns with a single update!" do
      allow(Evaluation::Dataset).to receive(:find).and_return(dataset)
      allow(dataset).to receive(:update!).and_call_original
      described_class.perform_now(dataset.id)
      expect(dataset).to have_received(:update!).once
    end

    it "clears the quality request marker" do
      dataset.update!(quality_requested_at: Time.current)
      described_class.perform_now(dataset.id)
      expect(dataset.reload.quality_requested_at).to be_nil
    end

    it "leaves the dataset fresh" do
      described_class.perform_now(dataset.id)
      expect(dataset.reload).not_to be_quality_stale
    end

    it "makes the dataset stale again after a sample is added" do
      described_class.perform_now(dataset.id)
      create(:evaluation_dataset_sample, dataset: dataset)
      expect(dataset.reload).to be_quality_stale
    end

    it "stores the digest read before the report, so a sample added meanwhile leaves the dataset stale" do
      allow(Evaluation::DatasetQuality).to receive(:call) do
        create(:evaluation_dataset_sample, dataset: dataset)
        report
      end
      described_class.perform_now(dataset.id)
      expect(dataset.reload).to be_quality_stale
    end

    it "clears the request marker and re-raises when the report fails", :aggregate_failures do
      dataset.update!(quality_requested_at: Time.current)
      allow(Evaluation::DatasetQuality).to receive(:call).and_raise(RuntimeError, "boom")
      expect { described_class.perform_now(dataset.id) }.to raise_error(RuntimeError, "boom")
      expect(dataset.reload.quality_requested_at).to be_nil
    end

    it "is a no-op for a deleted dataset" do
      id = dataset.id
      dataset.destroy!
      expect { described_class.perform_now(id) }.not_to raise_error
      expect(Evaluation::DatasetQuality).not_to have_received(:call)
    end
  end
end

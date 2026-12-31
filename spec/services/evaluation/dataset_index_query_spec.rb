require "rails_helper"

RSpec.describe Evaluation::DatasetIndexQuery do
  subject(:rows) { described_class.call.rows.index_by { |row| row.dataset.id } }

  let!(:fresh) { create(:evaluation_dataset, name: "fresh") }
  let!(:stale) { create(:evaluation_dataset, name: "stale") }
  let!(:never) { create(:evaluation_dataset, name: "never") }

  def compute!(dataset)
    Prosopite.pause do
      dataset.update!(quality_report: { "version" => 1 }, quality_computed_at: 1.hour.ago, quality_samples_digest: dataset.samples_digest)
    end
  end

  before do
    [ fresh, stale ].each do |dataset|
      create(:evaluation_dataset_sample, dataset: dataset)
      compute!(dataset)
    end
    create(:evaluation_dataset_sample, dataset: stale, input: { "email" => "subject: another" })
  end

  it "orders rows by dataset name" do
    expect(described_class.call.rows.map { |row| row.dataset.name }).to eq(%w[fresh never stale])
  end

  it "counts only active samples" do
    create(:evaluation_dataset_sample, dataset: fresh, input: { "email" => "gone" }, retired_at: Time.current)
    expect(rows.fetch(fresh.id).sample_count).to eq(1)
  end

  it "counts zero samples for an empty dataset" do
    expect(rows.fetch(never.id).sample_count).to eq(0)
  end

  it "marks a never-computed dataset :not_computed" do
    expect(rows.fetch(never.id).quality_state).to eq(:not_computed)
  end

  it "marks a report computed from the current samples :fresh" do
    expect(rows.fetch(fresh.id).quality_state).to eq(:fresh)
  end

  it "marks a report whose samples changed :stale" do
    expect(rows.fetch(stale.id).quality_state).to eq(:stale)
  end

  it "agrees with Dataset#quality_stale? when hints changed", :aggregate_failures do
    fresh.update!(metadata: { "hints" => [ "edge cases" ] })
    expect(fresh).to be_quality_stale
    expect(rows.fetch(fresh.id).quality_state).to eq(:stale)
  end

  it "runs a fixed number of queries regardless of the dataset count" do
    count = lambda do
      n = 0
      counter = ->(*, payload) { n += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.call.rows.size }
      n
    end
    before_count = count.call
    3.times { create(:evaluation_dataset_sample, dataset: create(:evaluation_dataset)) }
    expect(count.call).to eq(before_count)
  end
end

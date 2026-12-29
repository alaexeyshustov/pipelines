require "rails_helper"
require Rails.root.join("db/migrate/20261222090200_backfill_dataset_sample_ids_on_evaluation_experiments").to_s

RSpec.describe BackfillDatasetSampleIdsOnEvaluationExperiments do
  let(:dataset) { create(:evaluation_dataset) }
  let(:other_dataset) { create(:evaluation_dataset) }
  let!(:samples) { create_list(:evaluation_dataset_sample, 3, dataset: dataset) }
  let!(:retired) { create(:evaluation_dataset_sample, dataset: dataset, retired_at: Time.current) }
  let!(:experiment) { create(:evaluation_experiment, dataset: dataset) }
  let!(:other_experiment) { create(:evaluation_experiment, dataset: other_dataset) }

  def migrate_up = ActiveRecord::Migration.suppress_messages { described_class.new.migrate(:up) }

  it "records every sample the experiment's dataset has, retired ones included" do
    migrate_up

    expect(experiment.reload.dataset_sample_ids).to eq((samples + [ retired ]).map(&:id))
  end

  it "records [] for an experiment whose dataset has no samples" do
    migrate_up

    expect(other_experiment.reload.dataset_sample_ids).to eq([])
  end

  it "leaves no experiment without a recorded list" do
    migrate_up

    expect(Evaluation::Experiment.pluck(:dataset_sample_ids)).to all(be_an(Array))
  end
end

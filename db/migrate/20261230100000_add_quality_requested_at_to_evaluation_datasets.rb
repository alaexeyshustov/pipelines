# GH #403: set when a quality check is enqueued from the dataset page (double-click guard), cleared by the job.
class AddQualityRequestedAtToEvaluationDatasets < ActiveRecord::Migration[8.1]
  def change
    add_column :evaluation_datasets, :quality_requested_at, :datetime
  end
end

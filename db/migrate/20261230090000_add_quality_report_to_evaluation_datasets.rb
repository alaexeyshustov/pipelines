# GH #403: the stored dataset quality report. `quality_report` is Evaluation::DatasetQuality's report (with a
# `version` key), `quality_computed_at` when it was computed, `quality_samples_digest` the Dataset#samples_digest
# it was computed from; a different current digest means the report is stale.
class AddQualityReportToEvaluationDatasets < ActiveRecord::Migration[8.1]
  def change
    add_column :evaluation_datasets, :quality_report, :json
    add_column :evaluation_datasets, :quality_computed_at, :datetime
    add_column :evaluation_datasets, :quality_samples_digest, :string
  end
end

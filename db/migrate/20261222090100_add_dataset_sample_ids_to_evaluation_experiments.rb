# GH #403: an experiment records the dataset samples it ran on, so later edits to the dataset (retired or added
# samples) do not change what it shows or how its completion is judged. New rows start with [] and the job
# fills it at start.
class AddDatasetSampleIdsToEvaluationExperiments < ActiveRecord::Migration[8.1]
  def change
    add_column :evaluation_experiments, :dataset_sample_ids, :json, default: [], null: false
  end
end

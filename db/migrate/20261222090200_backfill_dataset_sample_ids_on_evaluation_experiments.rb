# Existing experiments ran on every sample their dataset had, so record those ids.
class BackfillDatasetSampleIdsOnEvaluationExperiments < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      UPDATE evaluation_experiments
      SET dataset_sample_ids = (
        SELECT json_group_array(id) FROM (
          SELECT id FROM evaluation_dataset_samples
          WHERE evaluation_dataset_samples.dataset_id = evaluation_experiments.dataset_id
          ORDER BY id
        )
      )
    SQL
  end

  def down; end
end

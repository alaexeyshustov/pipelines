# GH #403: datasets can be tracked as files in git. `source` is "db" (seeded or generated in the app) or "file"
# (imported from evals/datasets/<agent>/<name>.jsonl); `source_path` is that file's path under the root.
# `metadata` records how a db dataset was generated. A sample's `content_key` is Evaluation::ContentKey;
# `retired_at` marks a sample whose line left the file (kept so recorded results stay).
class AddTrackedFileColumnsToEvaluationDatasets < ActiveRecord::Migration[8.1]
  def change
    add_column :evaluation_datasets, :source, :string, default: "db", null: false
    add_column :evaluation_datasets, :source_path, :string
    add_column :evaluation_datasets, :metadata, :json
    add_index :evaluation_datasets, :source_path, unique: true, where: "source_path IS NOT NULL"

    add_column :evaluation_dataset_samples, :content_key, :string
    add_column :evaluation_dataset_samples, :retired_at, :datetime
    add_index :evaluation_dataset_samples, %i[dataset_id content_key], unique: true, where: "content_key IS NOT NULL"
  end
end

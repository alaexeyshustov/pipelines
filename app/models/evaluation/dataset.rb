module Evaluation
  class Dataset < ApplicationRecord
    self.table_name = "evaluation_datasets"
    # Declared before the dependent: :destroy associations so it runs first: loads what each sample's destroy needs in one query each.
    before_destroy { ActiveRecord::Associations::Preloader.new(records: dataset_samples.to_a, associations: %i[samples embeddings]).call }

    has_many :dataset_samples, class_name: "Evaluation::DatasetSample", dependent: :destroy
    has_many :experiments, class_name: "Evaluation::Experiment", dependent: :destroy
    SAMPLE_COUNT = 1..50
    DEFAULT_SAMPLE_COUNT = 20
    # <agent slug>/<name slug>.jsonl under the datasets root; see Evaluation::DatasetFile.path_for.
    SOURCE_PATH_FORMAT = %r{\A[a-z0-9_]+/[a-z0-9_-]+\.jsonl\z}

    # "db": seeded from production runs or generated in the app. "file": imported from a tracked file.
    enum :source, { db: "db", file: "file" }, default: "db", prefix: :source

    validates :name, presence: true, length: { maximum: 255 }
    validates :source_path, format: { with: SOURCE_PATH_FORMAT }, uniqueness: true, allow_nil: true

    scope :for_agent, ->(name) { where(agent_name: name) }
    scope :with_record_counts, -> {
      joins("LEFT OUTER JOIN evaluation_dataset_samples ON evaluation_dataset_samples.dataset_id = evaluation_datasets.id " \
            "AND evaluation_dataset_samples.retired_at IS NULL")
        .group("evaluation_datasets.id")
        .select("evaluation_datasets.*, COUNT(evaluation_dataset_samples.id) AS record_count")
        .order(:name)
    }

    # SHA-256 of the active sample ids and the generation hints: what a stored quality report was computed from.
    def self.digest_for(sample_ids, metadata)
      Digest::SHA256.hexdigest([ sample_ids.sort, metadata&.fetch("hints", nil) || [] ].to_json)
    end

    def samples_digest
      self.class.digest_for(dataset_samples.active.pluck(:id), metadata)
    end

    def quality_stale?
      quality_samples_digest != samples_digest
    end

    def quality_computed?
      quality_report.present?
    end
  end
end

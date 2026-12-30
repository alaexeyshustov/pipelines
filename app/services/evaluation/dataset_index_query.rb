module Evaluation
  # Datasets with active sample counts and quality state in two queries (no per-dataset queries).
  class DatasetIndexQuery
    Row = Data.define(:dataset, :sample_count, :quality_state)
    Result = Data.define(:rows)

    def self.call
      new.call
    end

    def call
      ids_by_dataset = active_sample_ids
      Result.new(rows: Evaluation::Dataset.order(:name).map { |dataset| row_for(dataset, ids_by_dataset[dataset.id] || []) })
    end

    private

    def active_sample_ids
      grouped = Hash.new { |hash, key| hash[key] = [] } # : Hash[Integer, Array[Integer]]
      Evaluation::DatasetSample.active.pluck(:dataset_id, :id).each { |dataset_id, id| grouped[dataset_id] << id }
      grouped
    end

    def row_for(dataset, sample_ids)
      Row.new(dataset: dataset, sample_count: sample_ids.size, quality_state: quality_state(dataset, sample_ids))
    end

    def quality_state(dataset, sample_ids)
      return :not_computed unless dataset.quality_computed?

      dataset.quality_samples_digest == Evaluation::Dataset.digest_for(sample_ids, dataset.metadata) ? :fresh : :stale
    end
  end
end

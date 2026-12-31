module Evaluation
  # Discrimination rows over the agent's production datasets (source "db" holding an active sample seeded from a run),
  # excluding the dataset itself.
  class ProductionDiscriminationQuery
    Result = Data.define(:dataset_ids, :rows)

    def self.call(dataset:)
      new(dataset:).call
    end

    def initialize(dataset:)
      @dataset = dataset
    end

    def call
      ids = dataset_ids
      Result.new(dataset_ids: ids, rows: ids.empty? ? [] : SampleDiscriminationQuery.rows_for(ids))
    end

    private

    def dataset_ids
      return [] if @dataset.agent_name.nil?

      seeded = DatasetSample.active.where.not(source_run_id: nil).select(:dataset_id)
      Dataset.source_db.where(agent_name: @dataset.agent_name).where.not(id: @dataset.id).where(id: seeded).order(:id).pluck(:id)
    end
  end
end

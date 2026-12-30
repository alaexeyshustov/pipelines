module Evaluation
  class SampleDiscriminationQuery
    Result = Data.define(:rows)

    COLUMNS = %w[
      evaluation_evaluation_results.dataset_sample_id evaluation_samples.prompt_id
      evaluation_experiments.sample_model evaluation_evaluation_results.experiment_id evaluation_evaluation_results.passed
    ].freeze
    KEYS = %i[dataset_sample_id prompt_id sample_model experiment_id passed].freeze

    def self.call(dataset:)
      new(dataset:).call
    end

    # Rows of the completed experiments of the given datasets, over those datasets' active samples.
    def self.rows_for(dataset_ids)
      results = EvaluationResult.joins(:sample, :experiment)
                                .where(evaluation_experiments: { dataset_id: dataset_ids, status: "completed" })
                                .where(dataset_sample_id: DatasetSample.active.where(dataset_id: dataset_ids).select(:id))
      results.order(:id).pluck(*COLUMNS).map { |values| KEYS.zip(values).to_h } # : Array[DatasetQuality::Discrimination::row]
    end

    def initialize(dataset:)
      @dataset = dataset
    end

    def call
      Result.new(rows: self.class.rows_for([ @dataset.id ]))
    end
  end
end

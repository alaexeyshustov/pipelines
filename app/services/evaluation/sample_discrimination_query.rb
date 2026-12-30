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

    def initialize(dataset:)
      @dataset = dataset
    end

    def call
      results = EvaluationResult.joins(:sample, :experiment)
                                .where(evaluation_experiments: { dataset_id: @dataset.id, status: "completed" })
                                .where(dataset_sample_id: @dataset.dataset_samples.active.select(:id))
      rows = results.order(:id).pluck(*COLUMNS).map { |values| KEYS.zip(values).to_h } # : Array[DatasetQuality::Discrimination::row]
      Result.new(rows:)
    end
  end
end

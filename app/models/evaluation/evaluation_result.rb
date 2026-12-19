module Evaluation
  class EvaluationResult < ApplicationRecord
    self.table_name = "evaluation_evaluation_results"
    belongs_to :experiment, class_name: "Evaluation::Experiment", optional: true
    belongs_to :dataset_sample, class_name: "Evaluation::DatasetSample", optional: true
    belongs_to :sample, class_name: "Evaluation::Sample", optional: true
    has_many :justifications, class_name: "Evaluation::Justification", dependent: :destroy
    validates :evaluator_class, presence: true

    accepts_nested_attributes_for :justifications, allow_destroy: true

    def self.overall_average(experiment)
      where(experiment: experiment).average(:score) # : Float?
    end

    def self.per_metric_averages(experiment)
      per_metric_averages_by_experiment([ experiment.id ]).fetch(experiment.id) { {} } # : Hash[String, Float?]
    end

    # One query for any number of experiments. A metric whose scores are all nil averages to nil.
    def self.per_metric_averages_by_experiment(experiment_ids)
      averages = average_scores_by_experiment_and_metric(experiment_ids)
      averages.group_by { |(experiment_id, _), _| experiment_id }
              .transform_values { |rows| rows.to_h { |(_, metric_name), average| [ metric_name.to_s, average&.to_f ] } }
    end

    def self.average_scores_by_experiment_and_metric(experiment_ids)
      joins(justification_join_source)
        .where(experiment_id: experiment_ids)
        .group(arel_table[:experiment_id], Justification.arel_table[:metric_name])
        .average(arel_table[:score]) # : Hash[[Integer, String], Float?]
    end

    def self.justification_join_source
      results_table        = arel_table
      justifications_table = Justification.arel_table
      results_table.join(justifications_table)
                   .on(justifications_table[:evaluation_result_id].eq(results_table[:id]))
                   .join_sources
    end
  end
end

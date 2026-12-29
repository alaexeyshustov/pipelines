module Evaluation
  # Read-only quality report for a dataset's active samples: input validity, duplicates, and how well graded
  # experiments tell variants apart. Computed on demand; nothing is stored.
  module DatasetQuality
    Report = Data.define(:dataset_id, :sample_count, :validity, :duplicates, :discrimination)

    def self.call(dataset:)
      samples = dataset.dataset_samples.active.order(:id).to_a
      Report.new(
        dataset_id: dataset.id,
        sample_count: samples.size,
        validity: validity(dataset, samples),
        duplicates: Duplicates.call(samples: samples.map { |s| duplicate_attrs(s) }, others: others(dataset)),
        discrimination: Discrimination.call(rows: SampleDiscriminationQuery.call(dataset:).rows, sample_ids: samples.map(&:id))
      )
    end

    def self.validity(dataset, samples)
      name = dataset.agent_name
      agent = name && Orchestration::Agent.named(name)
      Validity.call(samples: samples.map { |s| { id: s.id, input: s.input } }, schema: agent&.input_schema, agent_known: !agent.nil?)
    end

    def self.duplicate_attrs(sample)
      { id: sample.id, input: sample.input, expected_tool_calls: sample.expected_tool_calls, source_run_id: sample.source_run_id }
    end

    def self.others(dataset)
      return if dataset.agent_name.nil?

      siblings = Dataset.for_agent(dataset.agent_name).where.not(id: dataset.id)
      DatasetSample.active.where(dataset: siblings).order(:id).pluck(:dataset_id, :id, :input)
                   .map { |dataset_id, sample_id, input| { dataset_id:, sample_id:, input: } }
    end

    private_class_method :validity, :duplicate_attrs, :others
  end
end

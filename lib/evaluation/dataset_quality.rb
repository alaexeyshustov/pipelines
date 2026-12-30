module Evaluation
  # Read-only quality report for a dataset's active samples: input validity, duplicates, and how well graded
  # experiments tell variants apart. Computed on demand; nothing is stored.
  module DatasetQuality
    Report = Data.define(:dataset_id, :sample_count, :validity, :duplicates, :discrimination, :near_duplicates, :diversity, :realism, :coverage)

    # +semantic+ adds the embedding checks (they embed samples and call the coverage judge, so they are opt-in); otherwise those members are nil.
    def self.call(dataset:, semantic: false)
      samples = dataset.dataset_samples.active.order(:id).to_a
      semantic_report = semantic_sections(dataset, semantic)
      Report.new(
        dataset_id: dataset.id,
        sample_count: samples.size,
        validity: validity(dataset, samples),
        duplicates: duplicates(dataset, samples),
        discrimination: discrimination(dataset, samples),
        near_duplicates: semantic_report[:near_duplicates], diversity: semantic_report[:diversity], realism: semantic_report[:realism],
        coverage: semantic_report[:coverage]
      )
    end

    def self.duplicates(dataset, samples)
      Duplicates.call(samples: samples.map { |s| duplicate_attrs(s) }, others: others(dataset))
    end

    def self.discrimination(dataset, samples)
      Discrimination.call(rows: SampleDiscriminationQuery.call(dataset:).rows, sample_ids: samples.map(&:id))
    end

    def self.semantic_sections(dataset, semantic)
      semantic ? Semantic.call(dataset:) : { near_duplicates: nil, diversity: nil, realism: nil, coverage: nil }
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

    private_class_method :duplicates, :discrimination, :semantic_sections, :validity, :duplicate_attrs, :others
  end
end

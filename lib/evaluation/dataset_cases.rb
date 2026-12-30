module Evaluation
  # DatasetSample has no reference-answer column, so expected_output is unset and expected_tool_calls rides in metadata.
  module DatasetCases
    def self.call(dataset:)
      dataset.dataset_samples.active.order(:id).map { |sample| for_sample(sample) }
    end

    def self.for_sample(dataset_sample)
      case_for(id: dataset_sample.id, input: dataset_sample.input, expected_tool_calls: dataset_sample.expected_tool_calls)
    end

    def self.case_for(id:, input:, expected_tool_calls:)
      RubyLLM::Evaluation::Case.new(
        name: "sample-#{id}",
        inputs: input,
        metadata: { expected_tool_calls: expected_tool_calls || [] }
      )
    end
  end
end

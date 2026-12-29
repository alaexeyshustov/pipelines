module Evaluation
  # DatasetSample has no reference-answer column, so expected_output is unset and expected_tool_calls rides in metadata.
  module DatasetCases
    def self.call(dataset:)
      dataset.dataset_samples.active.order(:id).map { |sample| for_sample(sample) }
    end

    def self.for_sample(dataset_sample)
      RubyLLM::Evaluation::Case.new(
        name: "sample-#{dataset_sample.id}",
        inputs: dataset_sample.input,
        metadata: { expected_tool_calls: dataset_sample.expected_tool_calls || [] }
      )
    end
  end
end

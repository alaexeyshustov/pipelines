module Evaluation
  module Judge
    # RubyLLM::Judge only accepts JSON-compatible data, so round-trip the payload through JSON.
    class Input
      def self.call(sample:, dataset_sample:)
        prompt = sample.prompt
        payload = {
          instructions: prompt&.system_prompt,
          input: dataset_sample.input,
          actual_tool_calls: sample.tool_calls || [],
          output: JSON::Helpers.safe_parse(sample.output, fallback: sample.output.to_s),
          expected_tool_calls: dataset_sample.expected_tool_calls,
          output_schema: prompt&.output_schema.presence
        }
        JSON.parse(payload.compact.to_json) # : json_object
      end
    end
  end
end

module Evaluation
  module DatasetQuality
    # Checks each sample input against the agent's input_schema. Errors carry the path only, never input values.
    module Validity
      def self.call(samples:, schema:, agent_known:)
        return unchecked("no_agent", samples) unless agent_known
        return unchecked("no_schema", samples) if schema.nil?

        invalid = samples.filter_map { |sample| failure(sample, schema) }
        { status: "checked", valid: samples.size - invalid.size, total: samples.size, invalid: }
      end

      def self.unchecked(status, samples)
        { status:, valid: nil, total: samples.size, invalid: [] }
      end

      def self.failure(sample, schema)
        Orchestration::SchemaValidator.new(schema).validate!(sample[:input])
        nil
      rescue Orchestration::SchemaValidator::Error => e
        { sample_id: sample[:id], error: e.message }
      end

      private_class_method :unchecked, :failure
    end
  end
end

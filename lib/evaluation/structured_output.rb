module Evaluation
  # Providers return schema-constrained output either already parsed as a Hash or as JSON text.
  class StructuredOutput
    def self.from(message)
      content = message.content
      return content if content.is_a?(Hash)

      parsed = message.parsed
      raise ArgumentError, "Structured output is not an object" unless parsed.is_a?(Hash)

      parsed
    end
  end
end

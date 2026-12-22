require "digest"

module Evaluation
  module ContentKey
    module_function

    def call(input:, expected_tool_calls:)
      Digest::SHA256.hexdigest(
        JSON.generate(canonical({ "input" => input, "expected_tool_calls" => expected_tool_calls || [] }))
      )
    end

    def canonical(value)
      case value
      when Hash then value.to_h { |key, item| [ key.to_s, canonical(item) ] }.sort.to_h
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end
  end
end

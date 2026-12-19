module Evaluation
  class PromptCreator
    Result = Data.define(:prompt)

    def self.call(name:, system_prompt:, user_prompt:, output_schema: nil, origin:)
      new(name:, system_prompt:, user_prompt:, output_schema:, origin:).call
    end

    def initialize(name:, system_prompt:, user_prompt:, output_schema: nil, origin:)
      @attributes = { name:, system_prompt:, user_prompt:, output_schema:, metadata: origin.to_metadata_json }
    end

    def call
      prompt = Evaluation::Prompt.create!(**@attributes)
      Evaluation::PromptAutoEvalJob.perform_later(prompt_id: prompt.id)
      Result.new(prompt:)
    end
  end
end

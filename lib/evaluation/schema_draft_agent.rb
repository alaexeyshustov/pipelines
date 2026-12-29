module Evaluation
  class SchemaDraftAgent < AuxiliaryAgent
    temperature 0

    instructions <<~PROMPT
      You are a JSON Schema designer. Given an AI agent's system prompt, write the JSON Schema (draft 2020-12) of
      the input the agent receives. Use only the keywords type, properties, required, items and enum. List in
      required only the keys the prompt documents as always present. Do not set additionalProperties.
      Return ONLY the JSON Schema object, with no explanation or markdown.
    PROMPT
  end
end

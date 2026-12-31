module Evaluation
  class SyntheticDatasetJob < ApplicationJob
    queue_as :default

    SYSTEM_PROMPT = <<~PROMPT.freeze
      You are a data generator. Given an AI agent's description and task, generate realistic
      input examples that the agent would receive in production.
      Return ONLY a JSON array of input objects. Each element must be a JSON object matching
      the agent's expected input format. Do not include any explanation or markdown.
    PROMPT

    DEFAULT_MODEL = LlmModels.evaluation
    MAX_HINTS_LENGTH = 1000

    def perform(draft_token:, agent_name:, count:, dataset_name: nil, hints: "", model: nil)
      model   = model || DEFAULT_MODEL
      raise ArgumentError, "Unknown agent: #{agent_name}" unless Evaluation::Prompt.exists?(name: agent_name)

      few_shot = fetch_few_shot_samples(agent_name)
      schema = Orchestration::Agent.named(agent_name)&.input_schema
      inputs, rejected = generate_accepted(agent_name, count, hints, few_shot.map(&:first), schema, model)
      persist_results(draft_token, agent_name, dataset_name, inputs, build_metadata(model, few_shot, rejected, schema, hints))
    rescue StandardError => e
      logger.error("[SyntheticDatasetJob] Failed for draft #{draft_token}: #{e.message}")
      update_draft(draft_token, status: "error", error_message: e.message)
    end

    private

    def generate_inputs(agent_name, count, hints, few_shot, schema, model)
      hint_text = HintLines.call(hints, limit: MAX_HINTS_LENGTH).join("\n")
      call_llm(build_user_message(system_prompt_text: fetch_system_prompt(agent_name), count: clamp_count(count), hints: hint_text, few_shot:, schema:), model)
    end

    def build_metadata(model, few_shot, rejected_count, schema, hints)
      metadata = { "generator" => self.class.name, "model" => model, "few_shot_run_ids" => few_shot.map(&:last),
                   "rejected_count" => rejected_count, "input_schema" => schema ? "validated" : "none" }
      lines = HintLines.call(hints, limit: MAX_HINTS_LENGTH)
      lines.empty? ? metadata : metadata.merge("hints" => lines)
    end

    # Drops inputs the agent's input schema rejects; no schema keeps all. Raises when nothing is left to keep.
    def accepted_inputs(generated, schema)
      return generated unless schema

      accepted = generated.select { |input| valid_input?(schema, input) }
      raise ArgumentError, "All #{generated.size} generated inputs were rejected by the agent input schema" if accepted.empty?

      accepted
    end

    # The accepted inputs and how many generated ones were dropped.
    def generate_accepted(agent_name, count, hints, few_shot, schema, model)
      generated = generate_inputs(agent_name, count, hints, few_shot, schema, model)
      accepted = accepted_inputs(generated, schema)
      [ accepted, generated.size - accepted.size ]
    end

    def valid_input?(schema, input)
      Orchestration::SchemaValidator.new(schema).validate!(input)
      true
    rescue Orchestration::SchemaValidator::Error
      false
    end

    def clamp_count(count)
      (Integer(count.to_s, 10, exception: false) || Evaluation::Dataset::DEFAULT_SAMPLE_COUNT).clamp(Evaluation::Dataset::SAMPLE_COUNT)
    end

    def persist_results(draft_token, agent_name, dataset_name, inputs, metadata)
      update_draft(draft_token, status: "complete", dataset_id: create_dataset_with_records(dataset_name, agent_name, inputs, metadata).id)
    end

    def fetch_system_prompt(agent_name)
      Evaluation::Prompt.latest_for_agent(agent_name)&.system_prompt.to_s
    end

    # [input, source_run_id] pairs from the agent's seeded (db) dataset; file datasets are never few-shot sources.
    def fetch_few_shot_samples(agent_name)
      dataset = Evaluation::Dataset.source_db.where(name: agent_name).first
      return [] unless dataset

      pairs = dataset.dataset_samples.active.where.not(source_run_id: nil).limit(3).pluck(:input, :source_run_id) # : Array[[ json_object_value, Integer ]]
      pairs.reject { |input, _| input.nil? }
    end

    def build_user_message(system_prompt_text:, count:, hints:, few_shot:, schema: nil)
      parts = [] # : Array[String]
      parts << "## Agent System Prompt\n#{system_prompt_text}" if system_prompt_text.present?
      parts << "## Input schema (every example must satisfy it)\n#{JSON.pretty_generate(schema)}" if schema
      parts << "## Number of examples to generate\n#{count}"
      parts << "## Additional hints\n#{hints}" if hints.present?
      if few_shot.any?
        samples = few_shot.map { |s| JSON.pretty_generate(s) }.join("\n---\n")
        parts << "## Example real inputs (few-shot)\n#{samples}"
      end
      parts.join("\n\n")
    end

    def call_llm(user_message, model)
      response = RubyLLM.chat(**LlmModels.ref(model).chat_options)
                        .with_temperature(0.7)
                        .with_instructions(SYSTEM_PROMPT)
                        .ask(user_message)

      parsed = JSON.parse(response.content.to_s)
      raise ArgumentError, "Expected JSON array from LLM" unless parsed.is_a?(Array)

      raise ArgumentError, "LLM returned an empty array of inputs" if parsed.empty?

      parsed
    end

    def create_dataset_with_records(dataset_name, agent_name, inputs, metadata)
      ActiveRecord::Base.transaction do
        dataset = Evaluation::Dataset.create!(
          name:        dataset_name,
          agent_name:  agent_name,
          description: "Synthetic – generated by LLM",
          metadata:    metadata
        )

        keyed_inputs(inputs).each do |key, input|
          Evaluation::DatasetSample.create!(dataset: dataset, input: input, content_key: key)
        end

        dataset
      end
    end

    # Drops repeated inputs: one content key is one sample per dataset.
    def keyed_inputs(inputs)
      inputs.index_by { |input| Evaluation::ContentKey.call(input: input, expected_tool_calls: nil) }
    end

    def update_draft(draft_token, status:, dataset_id: nil, error_message: nil)
      draft = Evaluation::WizardDraft.find_by(session_token: draft_token)
      return unless draft

      generation = { "status" => status } # : { "status" => String, ?"dataset_id" => Integer, ?"error_message" => String }
      generation["dataset_id"]    = dataset_id    if dataset_id
      generation["error_message"] = error_message if error_message

      draft.merge_payload!("dataset_generation" => generation)
    end
  end
end

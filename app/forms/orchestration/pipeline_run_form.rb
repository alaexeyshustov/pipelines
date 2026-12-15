module Orchestration
  class PipelineRunForm < ::BaseForm
    include SteepHacks

    attr_reader :pipeline_run

    validate :no_active_run
    validate :target_step_enabled, :target_step_startable, :target_step_inputs_available, if: :target_step
    validate :initial_input_valid, unless: :continues_source_run?

    # +target_step+ runs that step alone; a later step continues the latest run's chain, the first one starts a new chain.
    def initialize(pipeline:, initial_input_params: nil, target_step: nil)
      @pipeline = pipeline
      @initial_input_params = initial_input_params
      @target_step = target_step
    end

    def save
      return false unless valid?

      @pipeline_run = @pipeline.pipeline_runs.create(
        status: "pending",
        triggered_by: "manual",
        initial_input: run_initial_input,
        target_step:,
        source_run:
      )
      @pipeline_run.persisted?
    end

    private

    attr_reader :target_step

    def no_active_run
      return unless @pipeline.run_in_progress?

      errors.add(:base, "A run is already pending.")
    end

    def target_step_enabled
      errors.add(:base, "Step #{target_step&.name} is disabled.") unless target_step&.enabled?
    end

    def target_step_startable
      step = target_step
      return if step.nil? || !step.enabled? || @pipeline.startable_step?(step)

      errors.add(:base, "Run step #{previous_step&.name} first.")
    end

    # Dry-runs the step's input mappings on the outputs it would start from, so a missing output is refused up front.
    def target_step_inputs_available
      return unless errors.empty?

      outputs = UpstreamOutputs.for(source_run).merge(initial_outputs)
      target_step.step_actions.each { |step_action| resolve_mapping(step_action, outputs) }
    rescue InputMappingResolver::UnknownOutputKey, InputMappingResolver::MissingPath => e
      errors.add(:base, "#{target_step.name} needs output that is not available: #{e.message}")
    end

    def resolve_mapping(step_action, outputs)
      InputMappingResolver.new(input_mapping: step_action.input_mapping || empty_object, previous_outputs: outputs).resolve
    end

    def initial_outputs
      input = run_initial_input
      input.nil? ? Hash.new : { "_initial" => input }
    end

    # A later step continues the latest run; the first step (or a full run) has no source.
    def source_run
      return @source_run if defined?(@source_run)

      @source_run = target_step && !first_enabled_step? ? @pipeline.latest_run : nil
    end

    def first_enabled_step?
      @pipeline.enabled_steps.first&.id == target_step&.id
    end

    def continues_source_run?
      !source_run.nil?
    end

    def previous_step
      @pipeline.enabled_steps.where("position < ?", target_step.position).last
    end

    # The initial input of the chain root for a continued run, else what the dialog supplied.
    def run_initial_input
      source = source_run
      source ? source.source_chain.first.initial_input : extract_initial_input
    end

    def initial_input_valid
      return if @pipeline.initial_input_schema.blank?

      Orchestration::SchemaValidator.new(@pipeline.initial_input_schema).validate!(extract_initial_input)
    rescue Orchestration::SchemaValidator::Error => e
      errors.add(:base, e.message)
    end

    def extract_initial_input
      return @extracted_input if defined?(@extracted_input)

      @extracted_input = if @pipeline.initial_input_schema.blank?
        nil
      else
        user_input = @initial_input_params&.to_unsafe_h&.deep_stringify_keys || empty_object
        user_input.merge(hardcoded_values(@pipeline.initial_input_schema))
      end
    end

    def hardcoded_values(schema)
      collector = {} # : Hash[String, json_object_value]
      (schema["properties"] || empty_object).each_with_object(collector) do |(key, prop), memo|
        next unless prop["format"] == "hardcoded"

        memo[key] = hardcoded_value_for(prop)
      end
    end

    def hardcoded_value_for(prop)
      if prop["type"] == "array"
        prop["const"] || prop.dig("items", "enum") || []
      else
        prop["const"] || prop["enum"]&.first
      end
    end
  end
end

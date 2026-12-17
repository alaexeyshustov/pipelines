module Orchestration
  class StepComponent < ViewComponent::Base
    with_collection_parameter :step

    renders_many :detach_buttons, UI::LegacyDialogComponent
    renders_one :remove_button, UI::LegacyDialogComponent

    RUN_STARTABLE_CLASSES = %w[text-indigo-600 border-indigo-200 cursor-pointer hover:bg-indigo-50 transition-colors].freeze
    RUN_BLOCKED_CLASSES = %w[text-gray-400 border-gray-200 cursor-not-allowed].freeze

    def initialize(step:, step_counter:, step_iteration:, pipeline:, actions:,
                   upstream_schemas_per_step: {}, validator_results_per_step: {},
                   startable_step_ids: [], first_enabled_step_id: nil)
      @step = step
      @step_counter = step_counter
      @step_iteration = step_iteration
      @pipeline = pipeline
      @actions = actions
      @upstream_schemas = upstream_schemas_per_step.fetch(step.id, { "_initial" => nil })
      @validator_results = validator_results_per_step.fetch(step.id, [])
      @startable = startable_step_ids.include?(step.id)
      @first_enabled = step.id == first_enabled_step_id
    end

    def before_render
      @step.step_actions.each { |sa| setup_detach_button(sa) }
      setup_remove_button
    end

    private

    def setup_detach_button(sa)
      with_detach_button(
        label: "×",
        dialog_title: "Detach action \"#{sa.action.name}\"?",
        button_class: "ml-1 text-gray-400 hover:text-red-500 bg-transparent border-0 cursor-pointer p-0 font-bold"
      ) do |c|
        c.with_confirm_action do
          helpers.button_to(
            "Yes, detach",
            helpers.orchestration_pipeline_step_step_action_path(@pipeline, @step, sa),
            method: :delete,
            class: "px-4 py-2 text-sm text-white font-medium bg-red-600 rounded-lg hover:bg-red-700 cursor-pointer"
          )
        end
      end
    end

    def setup_remove_button
      with_remove_button(
        label: "Remove",
        dialog_title: "Remove step \"#{@step.name}\"?",
        button_class: "text-red-500 hover:text-red-700 bg-transparent border-0 cursor-pointer p-0 text-xs font-medium"
      ) do |c|
        c.with_confirm_action do
          helpers.button_to(
            "Yes, remove",
            helpers.orchestration_pipeline_step_path(@pipeline, @step),
            method: :delete,
            form: { data: { turbo_frame: "_top" } },
            class: "px-4 py-2 text-sm text-white font-medium bg-red-600 rounded-lg hover:bg-red-700 cursor-pointer"
          )
        end
      end
    end

    public

    def run_button?
      @step.enabled?
    end

    # The first enabled step with an initial input schema asks for the input first, as "Run now" does.
    def run_dialog?
      @startable && @first_enabled && @pipeline.initial_input_schema.present?
    end

    def run_button_hint
      "Run the previous step first, or wait for the current run to finish."
    end

    def run_button_classes
      text, border, *rest = @startable ? RUN_STARTABLE_CLASSES : RUN_BLOCKED_CLASSES
      "#{text} bg-transparent border #{border} rounded px-2 py-1 text-xs #{rest.join(' ')}"
    end

    def run_dialog_options
      { schema: @pipeline.initial_input_schema, step_id: @step.id, name_prefix: "initial_input" }
    end

    def move_up?
      !@step_iteration.first?
    end

    def move_down?
      !@step_iteration.last?
    end

    def name_classes
      @step.enabled? ? "font-medium text-gray-900" : "font-medium text-gray-400"
    end

    def toggle_label
      @step.enabled? ? "Disable" : "Enable"
    end

    def toggle_button_classes
      base = "bg-transparent border rounded px-2 py-1 text-xs cursor-pointer transition-colors"
      color = @step.enabled? ? "text-gray-500 border-gray-200 hover:bg-gray-50" : "text-green-600 border-green-200 hover:bg-green-50"
      "#{base} #{color}"
    end

    def actions_select_options
      @actions.map { |a| [ a.name, a.id ] }
    end

    def all_validator_errors
      @validator_results.flat_map(&:errors)
    end

    def validity_badge_classes
      if all_validator_errors.any?
        "inline-flex items-center px-2 py-0.5 rounded text-xs font-medium bg-red-100 text-red-700"
      else
        "inline-flex items-center px-2 py-0.5 rounded text-xs font-medium bg-green-100 text-green-700"
      end
    end

    def validity_badge_label
      if all_validator_errors.any?
        helpers.pluralize(all_validator_errors.size, "error")
      else
        "Valid"
      end
    end
  end
end

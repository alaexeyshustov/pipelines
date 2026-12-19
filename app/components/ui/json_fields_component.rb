module UI
  class JsonFieldsComponent < ViewComponent::Base
    INPUT_CLASSES    = "w-full border border-gray-300 rounded-lg px-3 py-2 text-sm " \
                       "focus:outline-none focus:ring-2 focus:ring-indigo-500".freeze
    CHECKBOX_CLASSES = "rounded border-gray-300 text-indigo-600".freeze
    LABEL_CLASSES    = "block text-sm font-medium text-gray-700 mb-1".freeze

    # +hints+ maps a field name to a line of context under that field (what the caller already knows, e.g. when each
    # mailbox was last synced). The component makes no queries, so the caller looks it up.
    def initialize(form:, schema:, name_prefix: nil, hints: {})
      @form        = form
      @schema      = schema
      @name_prefix = name_prefix
      @hints       = hints
    end

    def fields
      coercer.fields.map do |field|
        {
          name:     field.name,
          schema:   field.schema,
          kind:     field.kind,
          required: field.required,
          description: field.schema["description"],
          hint:     @hints[field.name]
        }
      end
    end

    def hardcoded_display(field_name)
      value = coercer.hardcoded_values[field_name]
      value.is_a?(Array) ? value.join(", ") : value.to_s
    end

    def input_name(field_name, array: false)
      base = @name_prefix ? "#{@name_prefix}[#{field_name}]" : field_name
      array ? "#{base}[]" : base
    end

    private

    def coercer
      @coercer ||= Orchestration::InitialInputCoercer.new(@schema)
    end
  end
end

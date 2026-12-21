module Orchestration
  # Turns the raw strings of a run's initial input (the run dialog's POST, the `bin/pipeline run` key=value pairs) into
  # the types the pipeline's initial_input_schema declares. Pure: it reads no records.
  class InitialInputCoercer
    BOOLEANS = { "true" => true, "false" => false, "1" => true, "0" => false }.freeze
    DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/
    DECIMAL_FORMAT = /\A[+-]?(\d+(\.\d+)?|\.\d+)([eE][+-]?\d+)?\z/

    Result = Data.define(:input, :errors)

    # One property of the schema. +cast+ validates and converts one raw value (a String or the Array a form posts).
    class Field
      attr_reader :name, :schema, :required

      def initialize(name:, schema:, required:)
        @name = name
        @schema = schema
        @required = required
      end

      def kind
        if hardcoded?              then :hardcoded
        elsif choices_array?       then :checkboxes
        elsif format == "date"     then :date
        elsif choices_string?      then :select
        elsif type == "boolean"    then :boolean
        elsif numeric?             then :number
        else :text
        end
      end

      def hardcoded? = format == "hardcoded"

      def array? = type == "array"

      def min_items = schema["minItems"].is_a?(Integer) ? schema["minItems"] : nil

      # The values an answer may take, for a field that lists them (an enum, or the items enum of an array).
      def choices
        list = array? ? items["enum"] : schema["enum"]
        list.is_a?(Array) ? list.map(&:to_s) : []
      end

      # What the field accepts, in words.
      def accepted_values
        return choices.join(", ") if choices.any?

        case kind
        when :date    then "YYYY-MM-DD"
        when :boolean then "true or false"
        when :number  then type == "integer" ? "an integer" : "a number"
        else array? ? "comma separated values" : "text"
        end
      end

      def usage = "#{name} (#{accepted_values})"

      # The value a hardcoded field always carries.
      def hardcoded_value
        if array?
          schema["const"] || items["enum"] || []
        else
          schema["const"] || (schema["enum"].is_a?(Array) ? schema["enum"].first : nil)
        end
      end

      # => [value, nil] or [nil, error message]
      def cast(raw)
        texts = raw.is_a?(Array) ? strings_of(raw) : raw
        return cast_array(texts) if array? && (texts.is_a?(String) || texts.is_a?(Array))
        return cast_scalar(raw) if raw.is_a?(String)

        [ nil, "#{name} must be given as text" ]
      end

      private

      # The list as strings, or nil when any element is not a String.
      def strings_of(list) = list.all?(String) ? list.filter_map { |value| value if value.is_a?(String) } : nil

      def format = schema["format"]

      def type = schema["type"]

      def items = schema["items"].is_a?(Hash) ? schema["items"] : {}

      def numeric? = %w[integer number].include?(type)

      def choices_array? = array? && choices.any?

      def choices_string? = type == "string" && choices.any?

      def failure(message) = [ nil, "#{name} #{message}" ]

      def cast_scalar(raw)
        text = raw.strip
        case type
        when "boolean" then cast_boolean(text)
        when "integer" then in_enum(cast_integer(text))
        when "number"  then in_enum(cast_number(text))
        else cast_text(text)
        end
      end

      # Refuses a cast number the schema's enum does not list; values are compared, not their text (1.0 matches 1).
      def in_enum(result) = result.last || choices.empty? || Array(schema["enum"]).include?(result.first) ? result : unlisted

      def unlisted = failure("must be one of #{choices.join(', ')}")

      def cast_boolean(text)
        BOOLEANS.key?(text) ? [ BOOLEANS.fetch(text), nil ] : failure("must be true, false, 1 or 0")
      end

      def cast_integer(text)
        [ Integer(text, 10), nil ]
      rescue ArgumentError
        failure("must be an integer")
      end

      def cast_number(text)
        integer, = cast_integer(text)
        return [ integer, nil ] if integer

        number = DECIMAL_FORMAT.match?(text) ? Float(text) : Float::NAN
        number.finite? ? [ number, nil ] : failure("must be a number")
      end

      def cast_text(text)
        return failure("must be a date as YYYY-MM-DD") if format == "date" && !real_date?(text)
        return failure("must be one of #{choices.join(', ')}") if choices.any? && !choices.include?(text)

        [ text, nil ]
      end

      def real_date?(text)
        return false unless DATE_FORMAT.match?(text)

        Date.strptime(text, "%Y-%m-%d")
        true
      rescue Date::Error
        false
      end

      def cast_array(raw)
        texts = (raw.is_a?(String) ? raw.split(",") : raw).map(&:strip).reject(&:empty?)
        error = array_error(texts)
        return failure(error) if error

        cast_items(texts)
      end

      # Each item is cast like a field of the declared item type.
      def cast_items(texts)
        item = Field.new(name:, schema: items, required: false)
        results = texts.map { |text| item.cast(text) }
        error = results.filter_map(&:last).first
        error ? [ nil, error ] : [ results.map(&:first), nil ]
      end

      def array_error(values)
        stray = choices.any? ? values - choices : [] # : Array[String]
        return "must only contain #{choices.join(', ')}" if stray.any?

        minimum = min_items
        "needs at least #{minimum} #{minimum == 1 ? 'value' : 'values'}" if minimum && values.size < minimum
      end
    end

    def initialize(schema)
      @schema = schema
    end

    def fields
      @fields ||= properties.filter_map do |name, property|
        Field.new(name:, schema: property, required: required_names.include?(name)) if property.is_a?(Hash)
      end
    end

    def field(name) = fields.find { |candidate| candidate.name == name } || raise(KeyError, name)

    # Casts the given values. A blank String is absent; an absent boolean is false. Unknown and hardcoded keys are
    # errors. The hardcoded values are not part of the input (see #hardcoded_values), nor are missing required fields
    # reported (see #missing_required).
    def coerce(raw)
      errors = unsettable_keys(raw).map { |key| "#{key} is not an input of this pipeline" }
      input = {} # : Hash[String, json_object_value]
      fields.each do |field|
        next if field.hardcoded?

        value, error = coerce_field(field, raw[field.name])
        errors << error if error
        input[field.name] = value unless value.nil?
      end
      Result.new(input:, errors:)
    end

    # Names of the required fields the raw input leaves blank. A boolean (absent is false) or hardcoded field is never
    # missing.
    def missing_required(raw)
      fields.select { |field| field.required && askable?(field) && missing?(field, raw[field.name]) }.map(&:name)
    end

    def hardcoded_values
      fields.select(&:hardcoded?).to_h { |field| [ field.name, field.hardcoded_value ] }
    end

    private

    def properties
      value = @schema["properties"]
      value.is_a?(Hash) ? value : {} # : json_object
    end

    def required_names
      value = @schema["required"]
      value.is_a?(Array) ? value.map(&:to_s) : [] # : Array[String]
    end

    def askable?(field) = !field.hardcoded? && field.kind != :boolean

    # A required array without minItems takes "" as the empty list (see #coerce_field), so it is given.
    def missing?(field, value)
      return false if value == "" && field.array? && field.min_items.nil?

      blank?(value)
    end

    def blank?(value) = value.nil? || value == [] || blank_text?(value)

    def unsettable_keys(raw)
      settable = fields.reject(&:hardcoded?).map(&:name)
      raw.keys - settable
    end

    def coerce_field(field, value)
      return [ false, nil ] if field.kind == :boolean && blank?(value)
      return field.cast([]) if value == "" && field.array? && field.required
      return [ nil, nil ] if blank_text?(value)

      field.cast(value)
    end

    def blank_text?(value) = value.nil? || (value.is_a?(String) && value.strip.empty?)
  end
end

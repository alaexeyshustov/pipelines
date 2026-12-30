module Orchestration
  class SchemaValidator
    Error = Class.new(StandardError)

    def initialize(schema)
      @schema = schema
    end

    def validate!(data)
      return if @schema.nil?

      validate_node!(data, @schema, "data")
    end

    SCALAR_TYPES = {
      "string"  => [ String ],
      "integer" => [ Integer ],
      "number"  => [ Numeric ],
      "boolean" => [ TrueClass, FalseClass ]
    }.freeze
    KNOWN_TYPES = (SCALAR_TYPES.keys + %w[object array null]).freeze

    ARTICLED = { "integer" => "an", "object" => "an", "array" => "an" }.freeze

    private

    def validate_node!(value, schema, path)
      return if schema.nil?

      validate_type!(value, schema, path)
      validate_enum!(value, schema["enum"], path)
    end

    # A union type is checked member by member; structure is validated for the member the value matches.
    def validate_type!(value, schema, path)
      types = type_names(schema["type"])
      return if types.empty?

      matched = types.find { |type| matches?(value, type) }
      return validate_structure!(value, schema, path, matched) if matched

      raise Error, type_message(path, types)
    end

    def validate_structure!(value, schema, path, type)
      if type == "object" && value.is_a?(Hash)
        validate_object!(value, schema, path)
      elsif type == "array" && value.is_a?(Array)
        validate_array!(value, schema, path)
      end
    end

    def type_names(raw)
      list = raw.is_a?(Array) ? raw : [ raw ]
      list.filter_map { |type| type if type.is_a?(String) && KNOWN_TYPES.include?(type) }
    end

    def matches?(value, type)
      case type
      when "object" then value.is_a?(Hash)
      when "array"  then value.is_a?(Array)
      when "null"   then value.nil?
      else (SCALAR_TYPES.fetch(type)).any? { |klass| value.is_a?(klass) }
      end
    end

    def type_message(path, types)
      return "#{path} must be #{ARTICLED.fetch(types.first, 'a')} #{types.first}" if types.one?

      "#{path} must be one of types: #{types.join(', ')}"
    end

    def validate_enum!(value, enum, path)
      return unless enum.is_a?(Array)
      return if enum.include?(value)

      raise Error, "#{path} must be one of: #{enum.map(&:inspect).join(', ')}"
    end

    def validate_object!(value, schema, path)
      validate_required_keys!(value, schema["required"], path)
      validate_object_properties!(value, schema["properties"], path)
    end

    def validate_required_keys!(value, required, path)
      return unless required.is_a?(Array)

      required.each do |key|
        next unless key.is_a?(String)

        raise Error, "#{path} missing required key: #{key}" unless value.key?(key)
      end
    end

    def validate_object_properties!(value, properties, path)
      return unless properties.is_a?(Hash)

      properties.each do |key, sub_schema|
        next unless key.is_a?(String)
        next unless sub_schema.is_a?(Hash)

        validate_node!(value[key], sub_schema, "#{path}.#{key}") if value.key?(key)
      end
    end

    def validate_array!(value, schema, path)
      items = schema["items"]
      if items.is_a?(Hash)
        value.each_with_index { |item, i| validate_node!(item, items, "#{path}[#{i}]") }
      end
    end
  end
end

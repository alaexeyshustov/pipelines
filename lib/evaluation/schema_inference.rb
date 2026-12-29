module Evaluation
  # Infers a JSON Schema from example inputs. Every input passes the schema it produces. Keywords are limited to
  # the ones Orchestration::SchemaValidator checks, so the draft is enforceable as is.
  module SchemaInference
    def self.call(inputs, max_enum: 5, min_repeats: 2)
      raise ArgumentError, "inputs must not be empty" if inputs.empty?

      values = JSON.parse(JSON.generate(inputs)) # : Array[json_object_value]
      sorted(node(values, max_enum, min_repeats)) # : json_object
    end

    def self.node(values, max_enum, min_repeats)
      types = type_names(values)
      schema = { "type" => types.one? ? types.first : types } # : json_object
      schema["enum"] = enum_of(values, max_enum, min_repeats) if types == [ "string" ]
      objects = values.grep(Hash) # : Array[json_object]
      arrays = values.grep(Array) # : Array[Array[json_object_value]]
      schema.merge!(object_keywords(objects, max_enum, min_repeats)) if types.include?("object")
      schema.merge!(array_keywords(arrays, max_enum, min_repeats)) if types.include?("array")
      schema.compact
    end

    # Sorted union of the seen types; integer folds into number.
    def self.type_names(values)
      names = values.map { |value| type_of(value) }.uniq
      (names.include?("number") ? names - [ "integer" ] : names).sort
    end

    def self.object_keywords(objects, max_enum, min_repeats)
      keys = objects.flat_map(&:keys).uniq
      having = keys.index_with { |key| objects.select { |object| object.key?(key) } }
      properties = having.to_h { |key, owners| [ key, node(owners.map { |owner| owner[key] }, max_enum, min_repeats) ] }
      { "required" => required_keys(having, objects.size), "properties" => properties }.compact
    end

    def self.required_keys(having, count)
      required = having.select { |_, owners| owners.size == count }.keys.sort
      required if required.any?
    end

    def self.array_keywords(arrays, max_enum, min_repeats)
      items = arrays.flatten(1)
      items.empty? ? {} : { "items" => node(items, max_enum, min_repeats) }
    end

    # Few distinct values, each seen at least min_repeats times: likely a closed set, not free text.
    def self.enum_of(values, max_enum, min_repeats)
      counts = values.tally
      return unless counts.size <= max_enum && counts.values.all? { |count| count >= min_repeats }

      counts.keys.sort
    end

    def self.type_of(value)
      case value
      when nil then "null"
      when String then "string"
      when Integer then "integer"
      when Float then "number"
      when true, false then "boolean"
      when Hash then "object"
      else "array"
      end
    end

    def self.sorted(value)
      case value
      when Hash then value.sort.to_h { |key, child| [ key, sorted(child) ] }
      when Array then value.map { |child| sorted(child) }
      else value
      end
    end

    private_class_method :node, :type_names, :object_keywords, :required_keys, :array_keywords, :enum_of, :type_of, :sorted
  end
end

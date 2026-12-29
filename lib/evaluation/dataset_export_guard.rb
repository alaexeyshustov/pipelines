module Evaluation
  # A string leaf of 20+ characters (squished, downcased) that is part of a production string, or contains one, counts as copied.
  # Checks sample inputs before they are written to a tracked file: no text copied from production runs and no
  # local database ids. Returns one message per violation; the messages name where, never the offending text.
  module DatasetExportGuard
    MIN_COPIED_LENGTH = 20
    # id, *_id, *_ids in any case (user_ID), and camelCase (userId, UserIds); not paid or android.
    ID_KEY = /\A(?:(?i:id|.*_ids?)|.*[a-z](?:Ids?|IDs?))\z/
    DIGITS = /\A\d+\z/

    module_function

    def call(inputs:, production_inputs:)
      known = production_strings(production_inputs)
      inputs.each_with_index.flat_map do |input, index|
        scan(input, "", known).map { |message| "input #{index + 1}: #{message}" }
      end
    end

    def production_strings(production_inputs)
      leaves = production_inputs.flat_map { |input| string_leaves(input) }
      leaves.map { |leaf| normalize(leaf) }.uniq
    end

    def string_leaves(value)
      case value
      when Hash then value.values.flat_map { |item| string_leaves(item) }
      when Array then value.flat_map { |item| string_leaves(item) }
      when String then [ value ]
      else []
      end
    end

    def scan(value, path, known)
      case value
      when Hash then value.flat_map { |key, item| scan_pair(key.to_s, item, path, known) }
      when Array then value.each_with_index.flat_map { |item, index| scan(item, "#{path}[#{index}]", known) }
      when String then copied?(value, known) ? [ "text at #{path} copies production text" ] : []
      else []
      end
    end

    def scan_pair(key, item, path, known)
      here = path.empty? ? key : "#{path}.#{key}"
      return [ "local database id at #{here}" ] if key.match?(ID_KEY) && database_id?(item)

      scan(item, here, known)
    end

    def database_id?(value)
      case value
      when Array then value.any? && value.all? { |item| database_id?(item) }
      else numeric_id?(value)
      end
    end

    def numeric_id?(value) = value.is_a?(Integer) || (value.is_a?(String) && value.match?(DIGITS))

    def copied?(text, known)
      normalized = normalize(text)
      return false if normalized.length < MIN_COPIED_LENGTH

      # Either the leaf is a piece of a production string, or it wraps one (a production text with words added).
      known.any? { |candidate| candidate.include?(normalized) || (candidate.length >= MIN_COPIED_LENGTH && normalized.include?(candidate)) }
    end

    def normalize(text) = text.squish.downcase
  end
end

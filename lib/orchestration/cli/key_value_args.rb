module Orchestration
  module Cli
    # Parses the `key=value` arguments of `bin/pipeline run`. A value may contain `=`; a repeated key keeps the last value.
    module KeyValueArgs
      # => [pairs, nil] or [nil, error message]
      def self.parse(args)
        pairs = {} # : Hash[String, String]
        args.each do |arg|
          key, separator, value = arg.partition("=")
          return [ nil, "'#{arg}' is not key=value" ] if separator.empty? || key.empty?

          pairs[key] = value
        end
        [ pairs, nil ]
      end
    end
  end
end

module Orchestration
  module Cli
    module KeyValueArgs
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

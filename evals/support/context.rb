require "json"

module Evals
  module Support
    # A case folder's context/*.json merged into one hash, and the Case built from it.
    #
    # The Case holds only what the judge may see: the context minus +expected+ and minus file references
    # (no bytes, no paths; a case's perform reads its file with +binread+). +expected+ is read here, by
    # assertions and metrics. Anything the judge may read beyond the inputs goes in +metadata+.
    class Context
      FILE_KEY = "file".freeze

      def initialize(case_dir)
        @case_dir = Pathname(case_dir)
        @data = @case_dir.join("context").glob("*.json").sort.map { JSON.parse(_1.read) }.reduce({}, :merge)
      end

      attr_reader :data

      def name = @case_dir.basename.to_s
      def expected = data.fetch("expected", {})

      def path(file) = @case_dir.join("context", file)
      def binread(file) = path(file).binread

      # Names of the files the context points at, for the existence check.
      def files = collect_files(data)

      def to_case(metadata: {})
        RubyLLM::Evaluation::Case.new(name:, inputs: without_files(data.except("expected")), metadata:)
      end

      private

      def collect_files(value)
        case value
        when Hash then value.flat_map { |key, item| key == FILE_KEY ? [ item ] : collect_files(item) }
        when Array then value.flat_map { collect_files(_1) }
        else []
        end
      end

      def without_files(value)
        case value
        when Hash then value.except(FILE_KEY).transform_values { without_files(_1) }
        when Array then value.map { without_files(_1) }
        else value
        end
      end
    end
  end
end

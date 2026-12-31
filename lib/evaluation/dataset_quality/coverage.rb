module Evaluation
  module DatasetQuality
    # Which of the dataset's hints its samples cover, from CoverageJudge's verdicts. Pure.
    module Coverage
      def self.call(verdicts:)
        return empty("no_hints") if verdicts.empty?

        { status: "ok", hints: verdicts, uncovered: verdicts.reject { |verdict| verdict[:covered] }.pluck(:hint) }
      end

      def self.too_large = empty("too_large")

      def self.unavailable(error) = { status: "unavailable", error:, hints: [], uncovered: [] }

      def self.empty(status) = { status:, hints: [], uncovered: [] }

      private_class_method :empty
    end
  end
end

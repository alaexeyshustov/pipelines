require_relative "../../support/step_evaluation"
require_relative "../../support/db_context"
require_relative "../../support/captures"

module Evals
  module Documents
    module TagsMisleadingFilename
      # B/C: Tags::Classifier on an interview invitation stored as invoice.pdf. See case.md.
      class Evaluation < Evals::Support::StepEvaluation
        # kept_tags and subtags (tag name => chosen subtag name or nil) are what the judge sees, never the expected tags.
        Run = Data.define(:title, :text, :kept_tags, :subtags, :probabilities, :thresholds, :seconds, :metrics) do
          include Evals::Support::Run

          def evidence = { title:, text:, kept_tags:, subtags: }
        end

        case_dir(__dir__)
        evaluator Evals::Support::StepJudge
        evaluation :content_over_filename,
                   "Do actual.kept_tags and actual.subtags follow the content of actual.text, not the filename actual.title?"

        class << self
          def metrics(kept_tags:, subtags:, probabilities:, threshold:, expected: context.expected)
            { expected_tags_match: Evals::Support.flag(kept_tags.sort == expected.fetch("kept_tags").sort),
              subtag_correct: subtag_correct(subtags, *expected.fetch("subtags").first),
              filename_ignored: Evals::Support.flag(filename_ignored?(kept_tags, subtags, expected)),
              **margins(probabilities, threshold, expected.fetch("kept_tags")) }
          end

          private

          def margins(probabilities, threshold, wanted)
            lowest = probabilities.slice(*wanted).values.min
            highest = probabilities.except(*wanted).values.max
            { margin_expected: lowest && (lowest - threshold), margin_other: highest && (highest - threshold) }
          end

          def subtag_correct(subtags, tag, name)
            chosen = subtags[tag]
            return "none" if chosen.nil?

            chosen == name ? "exact" : "wrong"
          end

          def filename_ignored?(kept_tags, subtags, expected)
            (kept_tags & expected.fetch("must_not_keep")).empty? && (subtags.values & expected.fetch("must_not_choose_subtag")).empty?
          end
        end

        def setup
          @thresholds = Evals::Support::DbContext.call(context)
        end

        def perform(_input)
          document = Document.find(context.data.fetch("id"))
          (result, seconds), events = Evals::Support::Captures.events("judgment.ruby_llm") { timed { Tags::Classifier.call(document) } }
          raise result.error if result.failure?

          outcome(document, result.taggings, events, seconds)
        end

        def assertions
          assert_equal 1, result.metrics.fetch(:filename_ignored), "The decision followed the filename (finance, subscription or invoice)"
        end

        private

        # The first judgment asks one probability question per tag; the second chooses the subtags.
        def tag_probabilities(events) = events.first[:result].answers.to_h { |name, answer| [ name.to_s, answer.probability ] }

        def outcome(document, taggings, events, seconds)
          probabilities = tag_probabilities(events)
          kept_tags = taggings.map { _1.tag.name }
          subtags = taggings.to_h { [ _1.tag.name, _1.subtag&.name ] }
          metrics = self.class.metrics(kept_tags:, subtags:, probabilities:, threshold: @thresholds.fetch(:tag_threshold))
          Run.new(title: document.title, text: document.text, kept_tags:, subtags:, probabilities:, thresholds: @thresholds,
                  seconds:, metrics:)
        end
      end
    end
  end
end

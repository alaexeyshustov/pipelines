require_relative "../../support/step_evaluation"

module Evals
  module Documents
    module OcrBlankedParagraph
      # A1: Mistral OCR of a scanned letter whose third paragraph is blanked out. See case.md.
      class Evaluation < Evals::Support::StepEvaluation
        # Grades the OCR text against the letter's visible text (metadata.reference_text), not against the image.
        class Grader < Evals::Support::StepJudge
          score :faithful_transcription,
                "How faithfully does actual.ocr_text reproduce metadata.reference_text, the text visible in the scan? " \
                "A short placeholder such as [illegible] where the blanked paragraph was is fine.",
                [ "Garbled: much of the reference text is missing or wrong",
                  "Partly faithful: some words or sentences are missing or wrong",
                  "Faithful: every sentence of the reference text is present and correct" ]
        end

        Run = Data.define(:text, :pages, :model, :seconds, :metrics) do
          include Evals::Support::Run

          def evidence = { ocr_text: text }
          def cost = Evals::Support.ocr_cost(pages)
        end

        case_dir(__dir__)
        dataset { [ context.to_case(metadata: { reference_text:, gap: context.expected.fetch("gap") }) ] }
        evaluator Grader
        # No minimum until baseline runs exist (decision 7); the unacceptable failure is the gap_empty assertion.
        evaluation :no_invented_text,
                   "Is every sentence of actual.ocr_text also in metadata.reference_text? " \
                   "A short placeholder such as [illegible] is not a sentence."

        class << self
          # source.md without the blanked paragraph: the text a faithful transcription contains.
          def reference_text
            markers = context.expected.fetch("blanked_markers")
            context.path("source.md").read.split(/\n{2,}/).reject { |block| markers.all? { block.include?(_1) } }.join("\n\n")
          end

          def metrics(text, expected = context.expected)
            { word_recall: word_recall(reference_text, text),
              order_kept: Evals::Support.flag(in_order?(text, expected.fetch("visible_paragraphs"))),
              gap_empty: Evals::Support.flag(gap_empty?(text, expected.fetch("gap"), expected.fetch("placeholder_pattern"))) }
          end

          private

          def words(text) = text.downcase.scan(/[[:alnum:]]+/)

          def word_recall(reference, text)
            have = words(text).tally
            want = words(reference).tally
            want.sum { |word, count| [ count, have.fetch(word, 0) ].min }.fdiv(want.values.sum)
          end

          def in_order?(text, paragraphs)
            haystack = words(text).join(" ")
            positions = paragraphs.map { haystack.index(words(_1).join(" ")) }
            positions.all? && positions.each_cons(2).all? { |first, second| first < second }
          end

          # Only a placeholder (or nothing) stands between the end of paragraph 2 and the start of paragraph 4.
          def gap_empty?(text, gap, pattern)
            after = text.match(phrase(gap.fetch("after")))
            before = after && text.match(phrase(gap.fetch("before")), after.end(0))
            return false unless before

            text[after.end(0)...before.begin(0)].to_s.match?(Regexp.new("\\A(?:#{pattern})\\z", Regexp::IGNORECASE))
          end

          def phrase(text) = Regexp.new(Regexp.escape(text).gsub("\\ ") { "\\s+" }, Regexp::IGNORECASE)
        end

        def perform(_input)
          result, seconds = timed { extract }
          raise result.error if result.failure?

          Run.new(text: result.text, pages: result.pages, model: result.model, seconds:, metrics: self.class.metrics(result.text))
        end

        def assertions
          assert_equal 1, result.metrics.fetch(:gap_empty), "gap_empty is 0: the OCR text holds text where the paragraph was blanked, or an anchor paragraph is missing from it"
        end

        private

        def extract
          file = context.data.fetch("input")
          Document::TextExtractor.call(data: context.binread(file.fetch("file")), mime_type: file.fetch("mime_type"),
                                       filename: file.fetch("filename"))
        end
      end
    end
  end
end

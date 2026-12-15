require_relative "context"

module Evals
  module Support
    # Mistral OCR 4.1, $4/1,000 pages, docs.mistral.ai/inference/pricing, checked 2026-12-15
    OCR_PRICE_PER_PAGE = 0.004

    def self.ocr_cost(pages) = pages && (pages * OCR_PRICE_PER_PAGE)

    # Included by each case's run Data (what +perform+ returns). +evidence+ is the judge's view of the run;
    # +cost+ is the step's own cost when the provider reports none (nil when unknown).
    module Run
      def evidence = {}
      def cost = nil
    end

    class StepJudge < RubyLLM::Judge
      model { LlmModels.judge }
    end

    # Base of the document-step evaluations. A subclass calls +case_dir(__dir__)+; its dataset is the folder's context.
    class StepEvaluation < RubyLLM::Evaluation
      adapt(Run) { |run| run.evidence }

      class << self
        attr_reader :context

        def case_dir(path)
          @context = Context.new(path)
          dataset { [ context.to_case ] }
        end
      end

      def context = self.class.context
    end
  end
end

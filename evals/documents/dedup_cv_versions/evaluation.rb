require_relative "../../support/step_evaluation"
require_relative "../../support/db_context"

module Evals
  module Documents
    module DedupCvVersions
      # D: Embeddings::Embed on local Ollama, then Document::DetectDuplicates. See case.md.
      class Evaluation < Evals::Support::StepEvaluation
        # No judge and no price: the embedding tokens are in the trial's usage. The vectors are the artifact of the step.
        Run = Data.define(:similarities, :flagged, :vectors, :thresholds, :seconds, :metrics) do
          include Evals::Support::Run
        end

        case_dir(__dir__)
        evaluator false

        class << self
          # The key of an unordered pair of document keys, e.g. "v1/v2".
          def pair_key(first, second) = [ first, second ].sort.join("/")

          # similarities: pair_key => cosine similarity; flagged: [key, key] pairs recorded as duplicates.
          def metrics(similarities:, flagged:, threshold:, unchanged:, expected: context.expected)
            { flagged_set_correct: Evals::Support.flag(flagged.map(&:sort).to_set == expected.fetch("flagged_pairs").map(&:sort).to_set),
              **margins(similarities, threshold, expected),
              documents_unchanged: Evals::Support.flag(unchanged) }
          end

          private

          def margins(similarities, threshold, expected)
            flagged, kept_apart = expected.values_at("flagged_pairs", "not_flagged_pairs").map do |pairs|
              similarities.values_at(*pairs.map { pair_key(*_1) })
            end
            { margin_flagged: flagged.min - threshold, margin_not_flagged: threshold - kept_apart.max }
          end
        end

        def setup
          @thresholds = Evals::Support::DbContext.call(context)
        end

        def perform(input)
          keys = input.fetch("documents").to_h { [ _1.fetch("id"), _1.fetch("key") ] }
          before = snapshot
          _, seconds = timed { embed_and_detect(Document.where(id: keys.keys).order(:id).to_a) }
          outcome(keys, seconds, unchanged: snapshot == before)
        end

        # The other CV being flagged is reported through flagged_set_correct and the margins, not gated (case.md).
        def assertions
          assert_equal 1, result.metrics.fetch(:documents_unchanged), "The step changed a document"
        end

        private

        def outcome(keys, seconds, unchanged:)
          vectors = stored_vectors(keys)
          similarities = pairwise_similarities(vectors)
          flagged = DocumentDuplicate.pluck(:document_id, :duplicate_id).map { |first, second| keys.values_at(first, second) }
          metrics = self.class.metrics(similarities:, flagged:, threshold: @thresholds.fetch(:dedup_threshold), unchanged:)
          Run.new(similarities:, flagged:, vectors:, thresholds: @thresholds, seconds:, metrics:)
        end

        def snapshot = Document.order(:id).map(&:attributes)

        def embed_and_detect(documents)
          Embeddings::Embed.call(documents)
          documents.each { Document::DetectDuplicates.call(_1) }
        end

        def stored_vectors(keys)
          Embedding.where(embeddable_type: Document.polymorphic_name, embeddable_id: keys.keys, model: LlmModels.embedding)
                   .to_h { [ keys.fetch(_1.embeddable_id), _1.vector ] }
        end

        def pairwise_similarities(vectors)
          vectors.keys.combination(2).to_h { |first, second| [ self.class.pair_key(first, second), cosine(vectors[first], vectors[second]) ] }
        end

        def cosine(first, second)
          first.zip(second).sum { |a, b| a * b } / (Math.sqrt(first.sum { _1**2 }) * Math.sqrt(second.sum { _1**2 }))
        end
      end
    end
  end
end

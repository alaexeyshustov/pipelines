module Evaluation
  module DatasetQuality
    # Embedding-based checks: near-duplicates, diversity and realism. Embeds the active samples and the agent's
    # production samples, then reads the vectors back. Never raises: an embedding failure becomes an "unavailable" state.
    module Semantic
      MAX_SAMPLES = 500
      EMBED_SLICE = 32

      def self.call(dataset:, embedder: Embeddings::Embed)
        samples = dataset.dataset_samples.active.order(:id).to_a
        checks = embedding_checks(dataset, samples, embedder)
        { near_duplicates: checks[:near_duplicates], diversity: checks[:diversity], realism: checks[:realism], coverage: coverage(dataset, samples) }
      end

      def self.embedding_checks(dataset, samples, embedder)
        return states({ status: "too_large", samples: samples.size }) if samples.size > MAX_SAMPLES

        production = production_samples(dataset, samples)
        embed(embedder, samples + production.to_a)
        checks(samples, production)
      rescue StandardError => e
        states({ status: "unavailable", error: e.class.name.to_s })
      end

      # The judge is independent of the embedder: a failure on one side leaves the other side's sections alone.
      def self.coverage(dataset, samples)
        Coverage.call(verdicts: CoverageJudge.call(hints: Array(dataset.metadata&.dig("hints")), samples:))
      rescue CoverageJudge::TooLarge
        Coverage.too_large
      rescue StandardError => e
        Coverage.unavailable(e.class.name.to_s)
      end

      def self.states(state)
        { near_duplicates: state, diversity: state, realism: state }
      end

      # nil when the dataset is itself production (it holds samples seeded from runs): nothing to compare against.
      def self.production_samples(dataset, samples)
        return if dataset.source_db? && samples.any?(&:source_run_id)
        return [] if dataset.agent_name.nil?

        DatasetSample.active.where.not(source_run_id: nil).where(dataset: Dataset.source_db.where(agent_name: dataset.agent_name))
                     .order(id: :desc).limit(MAX_SAMPLES).to_a
      end

      def self.embed(embedder, records)
        records.each_slice(EMBED_SLICE) { |slice| embedder.call(slice) }
      end

      def self.checks(samples, production)
        vectors = vectors_for(samples)
        exact = Duplicates.call(samples: samples.map { |s| attrs(s) }, others: nil)[:exact].pluck(:sample_ids)
        {
          near_duplicates: { status: "ok", pairs: NearDuplicates.call(vectors:, exclude: exact)[:pairs] },
          diversity: Diversity.call(vectors:),
          realism: production ? Realism.call(vectors:, production_vectors: vectors_for(production)) : { status: "not_applicable" }
        }
      end

      def self.attrs(sample)
        { id: sample.id, input: sample.input, expected_tool_calls: sample.expected_tool_calls, source_run_id: sample.source_run_id }
      end

      def self.vectors_for(records)
        Embedding.where(embeddable_type: DatasetSample.polymorphic_name, embeddable_id: records.map(&:id), model: LlmModels.embedding)
                 .to_h { |embedding| [ embedding.embeddable_id, embedding.vector ] }
      end

      private_class_method :embedding_checks, :coverage, :states, :production_samples, :embed, :checks, :attrs, :vectors_for
    end
  end
end

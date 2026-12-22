class Embeddings::Embed
  Result = Data.define(:embedded, :unchanged, :skipped)
  Pending = Data.define(:record, :text, :digest)

  def self.call(records, model: LlmModels.embedding_ref, force: false)
    new(records, model:, force:).call
  end

  def initialize(records, model:, force:)
    @records = records
    @model = model
    @force = force
  end

  def call
    pending, skipped = candidates.partition { |candidate| candidate.text.present? }
    stale = stale_candidates(pending)
    store(stale)
    Result.new(embedded: stale.size, unchanged: pending.size - stale.size, skipped: skipped.size)
  end

  private

  def candidates
    @records.map do |record|
      text = Embeddings::Text.for(record)
      Pending.new(record:, text:, digest: Digest::SHA256.hexdigest(text))
    end
  end

  def stale_candidates(pending)
    return pending if @force

    digests = stored_digests(pending.map(&:record))
    pending.reject { |candidate| digests[[ candidate.record.class.polymorphic_name, candidate.record.id ]] == candidate.digest }
  end

  def stored_digests(records)
    return {} if records.empty?

    Embedding.where(embeddable: records, model: @model.model).pluck(:embeddable_type, :embeddable_id, :content_digest)
             .to_h { |type, id, digest| [ [ type, id ], digest ] }
  end

  def store(stale)
    vectors = Embeddings::Client.documents(stale.map(&:text), model: @model)
    stale.each_with_index do |candidate, index|
      Embedding.store!(candidate.record, model: @model.model, content_digest: candidate.digest, vector: vectors.fetch(index))
    end
  end
end

class Embedding < ApplicationRecord
  belongs_to :embeddable, polymorphic: true

  has_neighbors :vector, dimensions: Embeddings::Client::DIMENSIONS

  validates :model, :content_digest, presence: true
  validate :vector_not_zero

  class << self
    def store!(embeddable, model:, content_digest:, vector:)
      attributes = { model:, content_digest:, dimensions: vector.size, embedded_at: Time.current, vector: }
      new(attributes.merge(embeddable:)).validate! # upsert skips validations; uniqueness is the unique index's job
      stored = upsert(row_for(embeddable, attributes), unique_by: :index_embeddings_on_embeddable_and_model, returning: column_names)
      instantiate(stored.first).tap { |embedding| embedding.embeddable = embeddable }
    end

    def nearest(vector, type:, model:, scope: type.constantize.all, limit: 20)
      # select before nearest_neighbors, or neighbor selects every column (the 4 KB vectors included)
      where(embeddable_type: type, model:, embeddable_id: scope.unscope(:order, :limit, :offset, :includes, :preload).reselect(:id))
        .select(:id, :embeddable_type, :embeddable_id)
        .nearest_neighbors(:vector, vector, distance: "cosine")
        .limit(limit)
        .includes(:embeddable)
    end

    private

    def row_for(embeddable, attributes)
      { embeddable_type: embeddable.class.polymorphic_name, embeddable_id: embeddable.id, **attributes }
    end
  end

  private

  # vec_distance_cosine of an all-zero vector is NULL, and NULL sorts first, so it would top every search.
  def vector_not_zero
    errors.add(:vector, "must not be all zeros") if vector&.all?(&:zero?)
  end
end

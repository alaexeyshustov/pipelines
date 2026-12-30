module Evaluation
  class DatasetSample < ApplicationRecord
    self.table_name = "evaluation_dataset_samples"

    belongs_to :dataset, class_name: "Evaluation::Dataset"
    has_many :samples, class_name: "Evaluation::Sample", dependent: :destroy
    has_many :embeddings, as: :embeddable, dependent: :destroy

    validates :input, presence: true

    # A sample whose line left its dataset file is retired, not deleted: recorded results keep pointing at it.
    scope :active, -> { where(retired_at: nil) }
    scope :retired, -> { where.not(retired_at: nil) }

    def retired? = !retired_at.nil?

    # The string leaves of the input, depth first; Embeddings::Text joins them into the text that is embedded.
    def embedding_parts = string_leaves(input)

    private

    def string_leaves(value)
      case value
      when String then [ value ]
      when Hash then value.values.flat_map { |item| string_leaves(item) }
      when Array then value.flat_map { |item| string_leaves(item) }
      else []
      end
    end
  end
end

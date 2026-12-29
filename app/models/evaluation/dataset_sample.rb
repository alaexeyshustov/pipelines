module Evaluation
  class DatasetSample < ApplicationRecord
    self.table_name = "evaluation_dataset_samples"

    belongs_to :dataset, class_name: "Evaluation::Dataset"
    has_many :samples, class_name: "Evaluation::Sample", dependent: :destroy

    validates :input, presence: true

    # A sample whose line left its dataset file is retired, not deleted: recorded results keep pointing at it.
    scope :active, -> { where(retired_at: nil) }
    scope :retired, -> { where.not(retired_at: nil) }

    def retired? = !retired_at.nil?
  end
end

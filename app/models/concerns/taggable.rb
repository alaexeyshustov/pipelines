module Taggable
  extend ActiveSupport::Concern

  included do
    has_many :taggings, as: :taggable, dependent: :destroy
    has_many :tags, through: :taggings

    # Plain enum (not AASM): forced reclassification and changed Drive files move between any two states.
    enum :classification_status, { pending: "pending", tagged: "tagged", untagged: "untagged", failed: "failed" },
         default: :pending, validate: true

    scope :awaiting_tagging, ->(before:) { where(classification_status: %w[pending failed]).where(created_at: ...before) }
  end
end

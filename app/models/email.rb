class Email < ApplicationRecord
  PROVIDERS = Emails::PROVIDER_NAMES
  DEFAULT_BACKFILL_DAYS = 90

  include Taggable
  include FtsSearchable
  include Embeddable

  belongs_to :interview, optional: true

  validates :provider, inclusion: { in: PROVIDERS }
  validates :provider_message_id, :from_address, :date, presence: true
  validates :provider_message_id, uniqueness: { scope: :provider }

  def embedding_parts
    [ subject, Embeddings::Text.email_body(body, html_body) ]
  end

  def self.backfill_days
    Integer(Setting.fetch("email_backfill_days") || ENV.fetch("EMAIL_BACKFILL_DAYS", DEFAULT_BACKFILL_DAYS))
  end
end

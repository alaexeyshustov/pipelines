class Document < ApplicationRecord
  include Taggable
  include FtsSearchable
  include Embeddable

  EMAIL_ATTACHMENT = "email_attachment".freeze
  DRIVE = "drive".freeze
  SOURCES = [ EMAIL_ATTACHMENT, DRIVE ].freeze
  DRIVE_REF_PROVIDER = "drive".freeze

  belongs_to :email, optional: true
  has_many :document_duplicates, dependent: :destroy
  has_many :reverse_document_duplicates, class_name: "DocumentDuplicate", foreign_key: :duplicate_id,
                                         inverse_of: :duplicate, dependent: :destroy

  validates :title, :mime_type, :checksum, presence: true
  validates :text, exclusion: { in: [ nil ] }
  validates :checksum, uniqueness: true
  validates :source, inclusion: { in: SOURCES }

  def embedding_parts
    [ title, text ]
  end

  def openable_source_uri
    uri = URI.parse(source_url.to_s)
    uri if uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    nil
  end

  def self.ingest!(attributes)
    attributes = attributes.to_h.with_indifferent_access
    find_by(checksum: attributes[:checksum]) || create!(attributes)
  rescue ActiveRecord::RecordNotUnique
    find_by!(checksum: attributes[:checksum])
  end
end

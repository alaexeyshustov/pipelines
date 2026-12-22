class DocumentDuplicate < ApplicationRecord
  DEFAULT_THRESHOLD = 0.95

  belongs_to :document
  belongs_to :duplicate, class_name: "Document"

  enum :status, { pending: "pending", confirmed: "confirmed", dismissed: "dismissed" }, default: :pending

  validates :similarity, presence: true
  validate :distinct_documents

  scope :involving, ->(document) { where(document:).or(where(duplicate: document)) }

  def self.threshold
    Float(Setting.fetch("document_dedup_threshold") || ENV.fetch("DOCUMENT_DEDUP_THRESHOLD", DEFAULT_THRESHOLD))
  end

  def self.candidates_for(document)
    involving(document).where.not(status: :dismissed).includes(:document, :duplicate).order(:id)
  end

  def self.flag!(first, second, similarity:)
    low, high = ordered(first, second)
    record = find_or_initialize_by(document: low, duplicate: high)
    record.similarity = similarity if record.new_record? || record.pending?
    record.save!
    record
  rescue ActiveRecord::RecordNotUnique
    retry
  end

  def self.flag_all!(document, matches)
    existing = involving(document).index_by { |pair| [ pair.document_id, pair.duplicate_id ] }
    matches.map do |other, similarity|
      flag_known!(existing, document, other, similarity)
    rescue ActiveRecord::RecordNotUnique
      flag!(document, other, similarity:)
    end
  end

  def self.flag_known!(existing, document, other, similarity)
    low, high = ordered(document, other)
    record = existing[[ low.id, high.id ]] || new(document: low, duplicate: high)
    record.similarity = similarity if record.new_record? || record.pending?
    record.save!
    record
  end
  private_class_method :flag_known!

  def self.ordered(first, second)
    first.id <= second.id ? [ first, second ] : [ second, first ]
  end
  private_class_method :ordered

  def other(from)
    from.id == document_id ? duplicate : document
  end

  private

  def distinct_documents
    errors.add(:duplicate, "must differ from the document") if document_id == duplicate_id
  end
end

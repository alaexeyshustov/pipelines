class Document::ExtractionFailure < ApplicationRecord
  self.table_name = "document_extraction_failures"

  MAX_ATTEMPTS = 3

  validates :source, inclusion: { in: Document::SOURCES }
  validates :source_key, :error_class, presence: true

  def settled?(version)
    self.version == version && (permanent || attempts >= MAX_ATTEMPTS)
  end
end

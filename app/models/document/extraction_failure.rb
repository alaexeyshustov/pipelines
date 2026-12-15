# A file whose text extraction failed, remembered so later runs skip it (see Document::FailedFiles and
# docs/schemas.md). +source_key+ identifies the file within its +source+; +version+ is the file's content version
# (nil for an email attachment, which never changes). A permanent failure is final for its version; any other is
# retried until MAX_ATTEMPTS failures in a row.
class Document::ExtractionFailure < ApplicationRecord
  self.table_name = "document_extraction_failures"

  MAX_ATTEMPTS = 3

  validates :source, inclusion: { in: Document::SOURCES }
  validates :source_key, :error_class, presence: true

  def settled?(version)
    self.version == version && (permanent || attempts >= MAX_ATTEMPTS)
  end
end

class Document::IngestEmailAttachments
  Result = Data.define(:document_ids, :failed)

  def self.call(email)
    new(email).call
  end

  def initialize(email)
    @email = email
  end

  def call
    attachments = supported_attachments
    @failed_files = Document::FailedFiles.new(Document::EMAIL_ATTACHMENT, attachments.map { |attachment| source_key(attachment) })
    outcomes = attachments.map { |attachment| ingest_one(attachment) }
    Result.new(document_ids: outcomes.filter_map { |id, _error| id }.uniq, failed: outcomes.filter_map { |_id, error| error })
  end

  private

  def supported_attachments
    Emails.attachments(@email.provider, @email.provider_message_id)
          .map { |attachment| with_resolved_type(attachment) }
          .select { |attachment| Document::FileType.supported?(attachment[:mime_type]) }
  end

  def ingest_one(attachment)
    Orchestration::Heartbeat.beat
    key = source_key(attachment)
    return skipped(attachment) if @failed_files.settled?(key, nil)

    id = document_id(attachment)
    return failed(attachment, id) unless id.is_a?(Integer)

    @failed_files.clear(key)
    [ id, nil ]
  rescue StandardError => error
    failed(attachment, error)
  end

  def skipped(attachment)
    Rails.logger.info("Attachment #{attachment[:filename].inspect} of email #{@email.id} skipped: its extraction failed before")
    [ nil, nil ]
  end

  # Keyed by filename and size instead of attachment[:id], which is not stable across fetches.
  def source_key(attachment)
    [ @email.provider, @email.provider_message_id, attachment[:filename], attachment[:size] ].join(":")
  end

  def failed(attachment, error)
    @failed_files.record!(source_key(attachment), version: nil, filename: attachment[:filename], error:,
                                                  permanent: error.is_a?(Document::TextExtractor::Unextractable))
    Rails.logger.error("Attachment #{attachment[:filename].inspect} of email #{@email.id} failed: #{error.class}: #{error.message}")
    [ nil, "#{attachment[:filename]}: #{error.class}: #{error.message}" ]
  end

  def with_resolved_type(attachment)
    { id: attachment[:id], filename: attachment[:filename], size: attachment[:size],
      mime_type: Document::FileType.resolve(attachment[:mime_type], attachment[:filename]) }
  end

  def document_id(attachment)
    data = Emails.attachment(@email.provider, @email.provider_message_id, attachment[:id])
    checksum = Digest::SHA256.hexdigest(data)
    known = Document.find_by(checksum:)
    return known.id if known

    extraction = Document::TextExtractor.call(data:, mime_type: attachment[:mime_type].to_s, filename: attachment[:filename])
    extraction.error || ingest(attachment, checksum, extraction.text.to_s).id
  end

  def ingest(attachment, checksum, text)
    Document.ingest!(
      title: attachment[:filename], mime_type: attachment[:mime_type], text:, checksum:,
      source: Document::EMAIL_ATTACHMENT, source_url: @email.source_url, email_id: @email.id,
      source_ref: { provider: @email.provider, message_id: @email.provider_message_id, attachment_id: attachment[:id] }
    )
  end
end

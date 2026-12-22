class Document::SyncDriveJob < ApplicationJob
  SETTING_KEY = "drive_folder_ids".freeze

  def perform
    folder_ids = self.class.folder_ids
    return summary if folder_ids.empty?

    sync_all(Emails::Adapters::DriveFileFetcher.from_env, folder_ids)
    summary
  end

  def self.folder_ids
    Setting.fetch(SETTING_KEY).to_s.split(/[\s,]+/).filter_map do |value|
      id = value.match(%r{/folders/([^/?#]+)})&.[](1) || value
      id unless id.empty?
    end.uniq
  end

  private

  def summary
    @summary ||= { "created" => 0, "updated" => 0, "unchanged" => 0, "deleted" => 0, "failed" => 0, "requeued" => 0, "empty_folders" => 0, "merged" => 0, "relinked" => 0, "skipped_failed" => 0 }
  end

  def sync_all(fetcher, folder_ids)
    entries = fetcher.scan(folder_ids)
    empty_folder_ids = fetcher.empty_folders(folder_ids)
    existing = Document.where(source: Document::DRIVE).index_by { |document| document.source_ref["drive_file_id"] }
    gone = gone_documents(existing, entries, empty_folder_ids)

    entries.each { |entry| sync(fetcher, entry, existing[entry.id], gone) }
    delete_missing(gone, empty_folder_ids)
    requeue_untagged
  end

  # Drive returns an empty listing (not an error) for a revoked or mistyped folder id, so any empty whitelisted
  # folder skips deletions for the whole scan rather than wiping Documents (files aren't attributed to one folder).
  def gone_documents(existing, entries, empty_folder_ids)
    return {} if empty_folder_ids.any?

    existing.except(*entries.map(&:id)).values.index_by(&:checksum)
  end

  def sync(fetcher, entry, document, gone)
    drive_entry = Document::DriveEntry.new(entry)
    return unless drive_entry.supported?

    return summary["unchanged"] += 1 if drive_entry.unchanged?(document)
    return summary["skipped_failed"] += 1 if failed_files.settled?(entry.id, drive_entry.version)

    process(fetcher, drive_entry, document, gone)
    failed_files.clear(entry.id)
  rescue StandardError => error
    failed(entry, error)
  end

  def failed(entry, error)
    failed_files.record!(entry.id, version: Document::DriveEntry.new(entry).version, filename: entry.name, error:,
                                   permanent: error.is_a?(Document::TextExtractor::Unextractable))
    summary["failed"] += 1
    Rails.logger.error("Drive file #{entry.name.inspect} (#{entry.id}) failed: #{error.class}: #{error.message}")
  end

  def process(fetcher, drive_entry, document, gone)
    entry = drive_entry.entry
    file = fetcher.fetch(entry.id, name: entry.name, mime_type: entry.mime_type)
    checksum = Digest::SHA256.hexdigest(file.data)
    return if known_bytes?(checksum, drive_entry, document, gone)

    store(drive_entry.attributes(file, extract_text(file, entry.name), checksum), document)
  end

  def extract_text(file, filename)
    extraction = Document::TextExtractor.call(data: file.data, mime_type: file.mime_type, filename:)
    error = extraction.error
    raise error if error

    extraction.text.to_s
  end

  # Relink a gone Drive Document with matching bytes so its tags and duplicate decisions survive a re-upload;
  # destroy a changed file's own Document before merging so checksum uniqueness holds.
  def known_bytes?(checksum, drive_entry, document, gone)
    relinked = gone.delete(checksum)
    return false unless relinked || Document.where.not(id: document&.id).exists?(checksum:)

    merge_into_existing(document)
    relink(relinked, drive_entry) if relinked
    true
  end

  def merge_into_existing(document)
    return unless document

    document.destroy!
    summary["merged"] += 1
  end

  def relink(document, drive_entry)
    document.update!(**drive_entry.relink_attributes)
    summary["relinked"] += 1
  end

  def store(attributes, document)
    if document
      document.update!(**attributes)
      stored(document, "updated")
    else
      created = Document.ingest!(attributes)
      stored(created, "created") if created.previously_new_record?
    end
  end

  def stored(document, outcome)
    summary[outcome] += 1
    Document::EmbedJob.perform_later(document.id)
    queue_tagging(document.id)
  end

  def queue_tagging(document_id)
    queued_tagging << document_id
    Document::TagJob.perform_later(document_id)
  end

  def queued_tagging = @queued_tagging ||= []

  def failed_files = @failed_files ||= Document::FailedFiles.new(Document::DRIVE)

  def delete_missing(gone, empty_folder_ids)
    summary["empty_folders"] = empty_folder_ids.size
    return warn_empty(empty_folder_ids) if empty_folder_ids.any?

    gone.each_value do |document|
      document.destroy!
      summary["deleted"] += 1
    end
  end

  def warn_empty(folder_ids) = Rails.logger.warn("Drive folder(s) #{folder_ids.join(', ')} listed no files; deleting no Documents this scan")

  def requeue_untagged
    stale = Document.awaiting_tagging(before: Document::TagJob::REQUEUE_AFTER.ago).where(source: Document::DRIVE)
                    .where.not(id: queued_tagging).pluck(:id)
    stale.each { |document_id| Document::TagJob.perform_later(document_id) }
    summary["requeued"] = stale.size
  end
end

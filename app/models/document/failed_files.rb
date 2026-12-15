# The remembered extraction failures (Document::ExtractionFailure) of one source, loaded once so a run asks the
# database once, not per file. The caller classifies the error (+permanent:+), since the domain can't reference the
# extractor's error classes.
#
#   failed = Document::FailedFiles.new(Document::DRIVE)           # every row of the source
#   failed = Document::FailedFiles.new(Document::EMAIL_ATTACHMENT, keys)
#   next if failed.settled?(key, version)
#   failed.record!(key, version:, filename:, error:, permanent: true)
#   failed.clear(key)
class Document::FailedFiles
  def initialize(source, keys = nil)
    @source = source
    @rows = load(keys).index_by(&:source_key)
  end

  def settled?(key, version)
    @rows[key]&.settled?(version) || false
  end

  # A new failure, or one more for the same version; a new version starts over. Warns once when a transient failure
  # settles, since the file is then skipped until its row is deleted. A row another run inserted after the preload
  # (overlapping runs) is loaded and updated instead.
  def record!(key, version:, filename:, error:, permanent:)
    row = @rows[key] || Document::ExtractionFailure.new(source: @source, source_key: key, attempts: 0)
    row.attempts = next_attempt(row, version)
    row.update!(version:, filename:, error_class: error.class.name, message: error.message, permanent:)
    @rows[key] = row
    warn_settled(row) if !permanent && row.attempts == Document::ExtractionFailure::MAX_ATTEMPTS
  rescue ActiveRecord::RecordNotUnique
    raise unless adopt_concurrent(key)

    retry
  end

  def clear(key)
    @rows.delete(key)&.destroy!
  end

  private

  # Loads the row another run inserted for +key+; false when the row was already known (the conflict is not a race).
  def adopt_concurrent(key)
    return false if @rows.key?(key)

    @rows[key] = Document::ExtractionFailure.find_by!(source: @source, source_key: key)
    true
  end

  # One more failure on the same version; a new version starts over.
  def next_attempt(row, version) = row.version == version ? row.attempts + 1 : 1

  def load(keys)
    return [] if keys == []

    scope = Document::ExtractionFailure.where(source: @source)
    (keys ? scope.where(source_key: keys) : scope).to_a
  end

  def warn_settled(row)
    Rails.logger.warn("#{@source} file #{row.filename.inspect} (#{row.source_key}) failed #{row.attempts} times " \
                      "(#{row.error_class}: #{row.message}); skipped until its document_extraction_failures row is deleted")
  end
end

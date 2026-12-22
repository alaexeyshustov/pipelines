class Document::FailedFiles
  def initialize(source, keys = nil)
    @source = source
    @rows = load(keys).index_by(&:source_key)
  end

  def settled?(key, version)
    @rows[key]&.settled?(version) || false
  end

  # Caller passes +permanent:+ so this domain class does not depend on Document::TextExtractor's errors.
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

  # False if already known (not a race with another run) so non-race conflicts still raise.
  def adopt_concurrent(key)
    return false if @rows.key?(key)

    @rows[key] = Document::ExtractionFailure.find_by!(source: @source, source_key: key)
    true
  end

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

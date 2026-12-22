module Tags
  class ManualTaggingForm < ::BaseForm
    attribute :tag_id, :integer
    attribute :subtag_id, :integer

    def initialize(taggable:, tag_id: nil, subtag_id: nil)
      super(tag_id:, subtag_id: subtag_id.presence)
      @taggable = taggable
    end

    def save
      tag = Tag.find_by(id: tag_id)
      return fail_with(:tag, "must exist") unless tag

      tagging = @taggable.taggings.find_or_initialize_by(tag:)
      tagging.assign_attributes(subtag: (Subtag.find_by(id: subtag_id) if subtag_id), source: "manual", confidence: nil)
      return true if save_tagging(tagging)

      copy_errors(tagging)
    rescue ActiveRecord::RecordInvalid => error
      copy_errors(error.record)
    end

    private

    # Mark as tagged in the same transaction so the next ingestion run embeds it and ingests its attachments.
    def save_tagging(tagging)
      Tagging.transaction do
        tagging.save && @taggable.update!(classification_status: "tagged")
      end
    end

    def copy_errors(record)
      record.errors.each { |error| errors.add(error.attribute, error.message) }
      false
    end

    def fail_with(attribute, message)
      errors.add(attribute, message)
      false
    end
  end
end

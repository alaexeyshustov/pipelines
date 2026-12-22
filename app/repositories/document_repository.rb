module DocumentRepository
  AWAITING_CLASSIFICATION = %w[pending failed].freeze

  def self.awaiting_classification(ids) = Document.where(id: ids, classification_status: AWAITING_CLASSIFICATION).to_a

  def self.untagged_ids(ids) = Document.where(id: ids).where.not(classification_status: "tagged").ids

  def self.unembedded_tagged_among(ids) = unembedded_tagged.where(id: ids).to_a

  def self.attachment_ids_of_tagged(email_ids) = Document.where(email_id: Email.tagged.where(id: email_ids).select(:id)).ids

  def self.unfinished_attachment_ids
    attachments = Document.where(email_id: Email.tagged.select(:id))
    attachments.where(classification_status: AWAITING_CLASSIFICATION).ids + unembedded_tagged.merge(attachments).ids
  end

  def self.unembedded_tagged = Document.without_embedding(model: LlmModels.embedding).where(classification_status: "tagged")
  private_class_method :unembedded_tagged
end

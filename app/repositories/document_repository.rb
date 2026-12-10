# The Document reads of the Email Ingestion pipeline's executors (lib/orchestration/executors, ADR 0018).
module DocumentRepository
  AWAITING_CLASSIFICATION = %w[pending failed].freeze

  # The pending and failed documents among +ids+.
  def self.awaiting_classification(ids) = Document.where(id: ids, classification_status: AWAITING_CLASSIFICATION).to_a

  # Ids of the documents among +ids+ that are not tagged.
  def self.untagged_ids(ids) = Document.where(id: ids).where.not(classification_status: "tagged").ids

  # The tagged documents among +ids+ without an embedding for the current model.
  def self.unembedded_tagged_among(ids) = unembedded_tagged.where(id: ids).to_a

  # Ids of the documents of the tagged emails among +email_ids+.
  def self.attachment_ids_of_tagged(email_ids) = Document.where(email_id: Email.tagged.where(id: email_ids).select(:id)).ids

  # Ids of the documents of any tagged email that an earlier run left unfinished: pending, failed, or tagged without an
  # embedding for the current model.
  def self.unfinished_attachment_ids
    attachments = Document.where(email_id: Email.tagged.select(:id))
    attachments.where(classification_status: AWAITING_CLASSIFICATION).ids + unembedded_tagged.merge(attachments).ids
  end

  def self.unembedded_tagged = Document.without_embedding(model: LlmModels.embedding).where(classification_status: "tagged")
  private_class_method :unembedded_tagged
end

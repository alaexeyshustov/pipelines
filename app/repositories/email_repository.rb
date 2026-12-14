# The Email reads of the Email Ingestion pipeline's executors (lib/orchestration/executors, ADR 0018).
module EmailRepository
  AWAITING_CLASSIFICATION = %w[pending failed].freeze

  # The last sync per provider ("gmail" => Time); a provider never synced is missing, and one whose cursors carry no
  # last_synced_at (a first window run that failed) maps to nil.
  def self.last_synced_at_by_provider = Email::SyncCursor.group(:provider).maximum(:last_synced_at)

  # Ids of the pending and failed emails of +providers+ and of every tagged email without an embedding for the current
  # model: what an earlier run left unfinished.
  def self.backlog_ids(providers)
    Email.where(provider: providers, classification_status: AWAITING_CLASSIFICATION).ids + unembedded_tagged.ids
  end

  # The pending and failed emails among +ids+.
  def self.awaiting_classification(ids) = Email.where(id: ids, classification_status: AWAITING_CLASSIFICATION).to_a

  # Ids of the emails among +ids+ that are not tagged.
  def self.untagged_ids(ids) = Email.where(id: ids).where.not(classification_status: "tagged").ids

  # The tagged emails among +ids+ without an embedding for the current model.
  def self.unembedded_tagged_among(ids) = unembedded_tagged.where(id: ids).to_a

  # The tagged emails among +ids+ that have no Document yet (their attachments were never ingested).
  def self.tagged_without_documents(ids)
    Email.tagged.where(id: ids).where.not(id: Document.where.not(email_id: nil).select(:email_id)).to_a
  end

  def self.unembedded_tagged = Email.without_embedding(model: LlmModels.embedding).where(classification_status: "tagged")
  private_class_method :unembedded_tagged
end

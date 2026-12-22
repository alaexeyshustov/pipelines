module EmailRepository
  AWAITING_CLASSIFICATION = %w[pending failed].freeze

  def self.last_synced_at_by_provider = Email::SyncCursor.group(:provider).maximum(:last_synced_at)

  def self.backlog_ids(providers)
    Email.where(provider: providers, classification_status: AWAITING_CLASSIFICATION).ids + unembedded_tagged.ids
  end

  def self.awaiting_classification(ids) = Email.where(id: ids, classification_status: AWAITING_CLASSIFICATION).to_a

  def self.untagged_ids(ids) = Email.where(id: ids).where.not(classification_status: "tagged").ids

  def self.unembedded_tagged_among(ids) = unembedded_tagged.where(id: ids).to_a

  def self.tagged_without_documents(ids)
    Email.tagged.where(id: ids).where.not(id: Document.where.not(email_id: nil).select(:email_id)).to_a
  end

  def self.unembedded_tagged = Email.without_embedding(model: LlmModels.embedding).where(classification_status: "tagged")
  private_class_method :unembedded_tagged
end

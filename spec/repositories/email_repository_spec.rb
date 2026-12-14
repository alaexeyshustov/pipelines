require "rails_helper"

RSpec.describe EmailRepository do
  include EmbeddingHelpers

  def email(status, provider: "gmail") = create(:email, classification_status: status, provider:)

  describe ".last_synced_at_by_provider" do
    it "maps each synced provider to its latest sync" do
      latest = Time.zone.local(2026, 3, 2, 9)
      create(:email_sync_cursor, provider: "gmail", account: "a@x.com", last_synced_at: Time.zone.local(2026, 3, 1))
      create(:email_sync_cursor, provider: "gmail", account: "b@x.com", last_synced_at: latest)

      expect(described_class.last_synced_at_by_provider).to eq("gmail" => latest)
    end
  end

  describe ".backlog_ids" do
    it "lists the pending and failed emails of the providers and every tagged email without an embedding" do
      pending, failed = email("pending"), email("failed")
      other_provider = email("pending", provider: "yahoo")
      unembedded = email("tagged", provider: "yahoo")
      embed_as(email("tagged"), unit_vector(0))
      email("untagged")

      expect(described_class.backlog_ids(%w[gmail])).to contain_exactly(pending.id, failed.id, unembedded.id)
      expect(described_class.backlog_ids(%w[gmail])).not_to include(other_provider.id)
    end
  end

  describe ".awaiting_classification" do
    it "returns the pending and failed emails among the ids" do
      pending, failed, tagged = email("pending"), email("failed"), email("tagged")
      email("pending")

      expect(described_class.awaiting_classification([ pending.id, failed.id, tagged.id ])).to contain_exactly(pending, failed)
    end
  end

  describe ".untagged_ids" do
    it "returns the ids of the emails among the ids that are not tagged" do
      pending, untagged, tagged = email("pending"), email("untagged"), email("tagged")

      expect(described_class.untagged_ids([ pending.id, untagged.id, tagged.id ])).to contain_exactly(pending.id, untagged.id)
    end
  end

  describe ".unembedded_tagged_among" do
    it "returns the tagged emails among the ids without an embedding for the current model" do
      wanted = email("tagged")
      embedded = email("tagged").tap { |record| embed_as(record, unit_vector(0)) }
      other_model = email("tagged").tap { |record| embed_as(record, unit_vector(0), model: "other-model") }
      untagged = email("untagged")
      email("tagged")

      ids = [ wanted.id, embedded.id, other_model.id, untagged.id ]
      expect(described_class.unembedded_tagged_among(ids)).to contain_exactly(wanted, other_model)
    end
  end

  describe ".tagged_without_documents" do
    it "returns the tagged emails among the ids that have no Document" do
      fresh = email("tagged")
      ingested = email("tagged").tap { |record| create(:document, email: record) }
      untagged = email("untagged")
      email("tagged")

      expect(described_class.tagged_without_documents([ fresh.id, ingested.id, untagged.id ])).to eq([ fresh ])
    end
  end
end

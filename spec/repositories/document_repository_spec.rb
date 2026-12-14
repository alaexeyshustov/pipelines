require "rails_helper"

RSpec.describe DocumentRepository do
  include EmbeddingHelpers

  def document(status, email: nil) = create(:document, classification_status: status, email:)

  describe ".awaiting_classification" do
    it "returns the pending and failed documents among the ids" do
      pending, failed, tagged = document("pending"), document("failed"), document("tagged")
      document("pending")

      expect(described_class.awaiting_classification([ pending.id, failed.id, tagged.id ])).to contain_exactly(pending, failed)
    end
  end

  describe ".untagged_ids" do
    it "returns the ids of the documents among the ids that are not tagged" do
      failed, tagged = document("failed"), document("tagged")

      expect(described_class.untagged_ids([ failed.id, tagged.id ])).to eq([ failed.id ])
    end
  end

  describe ".unembedded_tagged_among" do
    it "returns the tagged documents among the ids without an embedding for the current model" do
      wanted = document("tagged")
      embedded = document("tagged").tap { |record| embed_as(record, unit_vector(0)) }
      untagged = document("untagged")

      expect(described_class.unembedded_tagged_among([ wanted.id, embedded.id, untagged.id ])).to eq([ wanted ])
    end
  end

  describe "attachments of tagged emails" do
    let(:tagged_email) { create(:email, classification_status: "tagged") }
    let(:other_tagged_email) { create(:email, classification_status: "tagged") }
    let(:untagged_email) { create(:email, classification_status: "untagged") }

    it ".attachment_ids_of_tagged returns the documents of the tagged emails among the ids" do
      attachment = document("tagged", email: tagged_email)
      document("tagged", email: other_tagged_email)
      document("pending", email: untagged_email)

      expect(described_class.attachment_ids_of_tagged([ tagged_email.id, untagged_email.id ])).to eq([ attachment.id ])
    end

    it ".unfinished_attachment_ids returns pending, failed and unembedded tagged attachments of any tagged email" do
      pending = document("pending", email: tagged_email)
      failed = document("failed", email: other_tagged_email)
      unembedded = document("tagged", email: tagged_email)
      embed_as(document("tagged", email: tagged_email), unit_vector(0))
      document("untagged", email: tagged_email)
      document("pending", email: untagged_email)
      document("pending")

      expect(described_class.unfinished_attachment_ids).to contain_exactly(pending.id, failed.id, unembedded.id)
    end
  end
end

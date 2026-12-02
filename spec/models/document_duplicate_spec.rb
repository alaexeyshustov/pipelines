require "rails_helper"

RSpec.describe DocumentDuplicate do
  let!(:older) { create(:document) }
  let!(:newer) { create(:document) }

  describe ".flag!" do
    it "records a pending pair in canonical order whichever way it is given" do
      duplicate = described_class.flag!(newer, older, similarity: 0.97)

      expect(duplicate).to have_attributes(document: older, duplicate: newer, similarity: 0.97, status: "pending")
    end

    it "is idempotent and refreshes the similarity of a pending pair" do
      described_class.flag!(older, newer, similarity: 0.96)

      expect { described_class.flag!(newer, older, similarity: 0.98) }.not_to change(described_class, :count)
      expect(described_class.sole.similarity).to eq(0.98)
    end

    it "keeps a dismissed pair dismissed" do
      described_class.flag!(older, newer, similarity: 0.96).dismissed!

      described_class.flag!(older, newer, similarity: 0.99)

      expect(described_class.sole).to have_attributes(status: "dismissed", similarity: 0.96)
    end

    it "rejects a document paired with itself" do
      expect { described_class.flag!(older, older, similarity: 1.0) }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe ".flag_all!" do
    let!(:third) { create(:document) }

    # Enumerates like an Array, but a rival writer inserts the pair after flag_all! has loaded its existing pairs.
    let(:racing_matches) do
      rival = -> { described_class.create!(document: older, duplicate: newer, similarity: 0.9) }
      stub_const("RacingMatches", Class.new do
        define_method(:initialize) { |matches| @matches = matches }
        define_method(:map) { |&block| rival.call.then { @matches.map(&block) } }
      end)
    end

    it "records every neighbour as a pending pair in canonical order and returns the records" do
      records = described_class.flag_all!(newer, [ [ older, 0.97 ], [ third, 0.96 ] ])

      expect(records).to all(be_persisted)
      expect(records.map { |r| [ r.document, r.duplicate, r.similarity, r.status ] })
        .to eq([ [ older, newer, 0.97, "pending" ], [ newer, third, 0.96, "pending" ] ])
    end

    it "refreshes the similarity of an existing pending pair without adding a row" do
      existing = described_class.flag!(older, newer, similarity: 0.95)

      records = nil
      expect { records = described_class.flag_all!(newer, [ [ older, 0.99 ] ]) }.not_to change(described_class, :count)
      expect(records).to eq([ existing ])
      expect(existing.reload.similarity).to eq(0.99)
    end

    it "refreshes a pending pair when the document is the lower id side" do
      existing = described_class.flag!(older, newer, similarity: 0.95)

      described_class.flag_all!(older, [ [ newer, 0.98 ] ])

      expect(existing.reload.similarity).to eq(0.98)
    end

    it "leaves confirmed and dismissed pairs untouched" do
      confirmed = described_class.flag!(older, newer, similarity: 0.96).tap(&:confirmed!)
      dismissed = described_class.flag!(older, third, similarity: 0.97).tap(&:dismissed!)

      described_class.flag_all!(older, [ [ newer, 0.99 ], [ third, 0.99 ] ])

      expect(described_class.order(:id).pluck(:id, :status, :similarity))
        .to eq([ [ confirmed.id, "confirmed", 0.96 ], [ dismissed.id, "dismissed", 0.97 ] ])
    end

    it "does not reuse a pair that belongs to another document" do
      described_class.flag!(newer, third, similarity: 0.96)

      described_class.flag_all!(older, [ [ newer, 0.97 ] ])

      expect(described_class.pluck(:document_id, :duplicate_id, :similarity))
        .to contain_exactly([ newer.id, third.id, 0.96 ], [ older.id, newer.id, 0.97 ])
    end

    it "rejects pairing a document with itself" do
      expect { described_class.flag_all!(older, [ [ older, 1.0 ] ]) }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "falls back to flag! when another writer inserts the pair first" do
      records = nil
      expect { records = described_class.flag_all!(older, racing_matches.new([ [ newer, 0.99 ] ])) }
        .to change(described_class, :count).by(1)

      expect(records.sole).to have_attributes(document_id: older.id, duplicate_id: newer.id, similarity: 0.99, status: "pending")
    end

    it "returns an empty list for no matches" do
      expect(described_class.flag_all!(older, [])).to eq([])
    end
  end

  describe "#other" do
    it "returns the document on the other side of the pair" do
      duplicate = described_class.flag!(older, newer, similarity: 0.97)

      expect([ duplicate.other(older), duplicate.other(newer) ]).to eq([ newer, older ])
    end
  end

  describe ".involving" do
    it "finds pairs on either side" do
      first = described_class.flag!(older, newer, similarity: 0.97)
      second = described_class.flag!(create(:document), newer, similarity: 0.96)

      expect(described_class.involving(newer)).to contain_exactly(first, second)
      expect(described_class.involving(older)).to contain_exactly(first)
    end
  end

  it "is removed with either document" do
    described_class.flag!(older, newer, similarity: 0.97)

    expect { newer.destroy! }.to change(described_class, :count).by(-1)
  end

  describe ".threshold" do
    it "defaults to 0.95" do
      expect(described_class.threshold).to eq(0.95)
    end

    it "reads the Setting before ENV" do
      Setting.set("document_dedup_threshold", "0.99")
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("DOCUMENT_DEDUP_THRESHOLD", anything).and_return("0.5")

      expect(described_class.threshold).to eq(0.99)
    end

    it "falls back to ENV" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("DOCUMENT_DEDUP_THRESHOLD", anything).and_return("0.99")

      expect(described_class.threshold).to eq(0.99)
    end
  end
end

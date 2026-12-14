require "rails_helper"

RSpec.describe ApplicationRepository do
  describe ".transaction" do
    it "returns the block's value and keeps its writes" do
      expect(described_class.transaction { create(:tag, name: "kept") && :done }).to eq(:done)
      expect(Tag.exists?(name: "kept")).to be(true)
    end

    it "rolls back and propagates an exception raised inside" do
      expect { described_class.transaction { create(:tag, name: "gone") && raise(ArgumentError, "boom") } }
        .to raise_error(ArgumentError, "boom")
      expect(Tag.exists?(name: "gone")).to be(false)
    end

    it "rolls back quietly on rollback! and returns nil" do
      expect(described_class.transaction { create(:tag, name: "gone") && described_class.rollback! }).to be_nil
      expect(Tag.exists?(name: "gone")).to be(false)
    end
  end

  it "names the errors a refused write raises" do
    expect(described_class::Error).to eq(ActiveRecord::ActiveRecordError)
  end

  describe ".save" do
    it "saves a valid record" do
      tag = Tag.new(name: "fresh")
      expect(described_class.save(tag)).to be(true)
      expect(tag).to be_persisted
    end

    it "returns false and sets errors for an invalid record" do
      tag = Tag.new(name: "")
      expect(described_class.save(tag)).to be(false)
      expect(tag.errors).not_to be_empty
    end
  end

  describe ".where_in" do
    it "returns the rows whose column holds one of the values" do
      wanted = create(:tag, name: "a")
      create(:tag, name: "b")
      expect(described_class.where_in(Tag, "name", %w[a c])).to eq([ wanted ])
    end
  end
end

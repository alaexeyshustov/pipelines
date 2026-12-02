require "rails_helper"

RSpec.describe TagPages::BaseController do
  let!(:tag) { create(:tag, name: "finance") }

  def assigned(name) = request.controller_instance.instance_variable_get(name)

  describe "#show" do
    it "loads the tag named by the subclass" do
      create(:tag, name: "medical")

      get tag_pages_finance_path

      expect(assigned(:@tag)).to eq(tag)
    end

    it "assigns no tag when the tag row is missing" do
      Tag.where(name: "child").destroy_all

      get tag_pages_child_path

      expect(assigned(:@tag)).to be_nil
    end

    it "lists only the subtags of the tag, ordered by name" do
      create(:subtag, tag:, name: "salary")
      create(:subtag, tag:, name: "bank")
      create(:subtag, tag: create(:tag, name: "medical"), name: "dentist")

      get tag_pages_finance_path

      expect(assigned(:@subtags).map(&:name)).to eq(%w[bank salary])
    end

    it "orders the subtags by name in SQL, not by the query planner's incidental index order" do
      get tag_pages_finance_path

      expect(assigned(:@subtags).to_sql).to include('ORDER BY "subtags"."name"')
    end

    it "assigns an empty subtag list when the tag row is missing" do
      Tag.where(name: "child").destroy_all

      get tag_pages_child_path

      expect(assigned(:@subtags)).to eq([])
    end

    it "builds the filter from the permitted query params only" do
      get tag_pages_finance_path,
          params: { q: "salary", subtag: "bank", type: "email", from: "2026-01-01", to: "2026-02-01", evil: "x" }

      expect(assigned(:@filter)).to have_attributes(
        q: "salary", subtag: "bank", type: "email", from: Date.new(2026, 1, 1), to: Date.new(2026, 2, 1)
      )
    end

    it "assigns the rows found by the search for this tag and filter" do
      email = create(:email, subject: "Bank statement", date: 2.days.ago)
      create(:tagging, taggable: email, tag:)
      other = create(:email, subject: "Dentist", date: 2.days.ago)
      create(:tagging, taggable: other, tag: create(:tag, name: "medical"))

      get tag_pages_finance_path

      expect(assigned(:@rows).map { |row| row.record.id }).to eq([ email.id ])
    end

    it "passes the filter to the search" do
      email = create(:email, subject: "Bank statement", date: 2.days.ago)
      create(:tagging, taggable: email, tag:)

      get tag_pages_finance_path, params: { type: "document" }

      expect(assigned(:@rows)).to be_empty
    end

    it "assigns no rows when the tag row is missing" do
      Tag.where(name: "child").destroy_all

      get tag_pages_child_path

      expect(assigned(:@rows)).to be_empty
    end
  end
end

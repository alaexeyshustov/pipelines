require "rails_helper"

RSpec.describe Emails::Adapters::GmailPaginator do
  let(:calls) { [] }
  let(:pages) { {} }
  let(:paginator) do
    described_class.new(max_results, offset) do |size, token|
      calls << [ size, token ]
      pages[token]
    end
  end
  let(:max_results) { 5 }
  let(:offset) { 12 }

  def page(count, next_page_token: nil)
    Struct.new(:messages, :next_page_token).new(Array.new(count) { |i| "m#{i}" }, next_page_token)
  end

  describe "#advance_page" do
    it "requests the smaller of the remaining offset and the page size, with the given token" do
      pages["tok"] = page(5, next_page_token: "next")

      paginator.send(:advance_page, 10, "tok")

      expect(calls).to eq([ [ 2, "tok" ] ])
    end

    it "requests max_results when more than a page remains" do
      pages[nil] = page(5, next_page_token: "next")

      paginator.send(:advance_page, 0, nil)

      expect(calls).to eq([ [ 5, nil ] ])
    end

    it "returns the fetched count and the next token when the page is full" do
      pages[nil] = page(5, next_page_token: "next")

      expect(paginator.send(:advance_page, 0, nil)).to eq([ 5, "next" ])
    end

    it "drops the next token when the page came back short" do
      pages[nil] = page(4, next_page_token: "next")

      expect(paginator.send(:advance_page, 0, nil)).to eq([ 4, nil ])
    end

    it "keeps a nil next token on a full last page" do
      pages[nil] = page(5)

      expect(paginator.send(:advance_page, 0, nil)).to eq([ 5, nil ])
    end

    it "treats a response without messages as an empty, final page" do
      pages[nil] = Struct.new(:messages, :next_page_token).new(nil, "next")

      expect(paginator.send(:advance_page, 0, nil)).to eq([ 0, nil ])
    end

    it "returns no progress and no token when the block returns nil" do
      expect(paginator.send(:advance_page, 0, nil)).to eq([ 0, nil ])
    end
  end

  describe "#messages" do
    let(:offset) { 0 }

    it "returns the first page's messages without skipping" do
      pages[nil] = page(3)

      expect(paginator.messages.size).to eq(3)
      expect(calls).to eq([ [ 5, nil ] ])
    end

    it "is empty when the block returns nil" do
      expect(paginator.messages).to eq([])
    end

    it "is empty when the response has no messages" do
      pages[nil] = Struct.new(:messages, :next_page_token).new(nil, nil)

      expect(paginator.messages).to eq([])
    end

    context "with an offset spanning several pages" do
      let(:offset) { 12 }

      it "skips whole pages, then fetches from the resulting token" do
        pages[nil] = page(5, next_page_token: "a")
        pages["a"] = page(5, next_page_token: "b")
        pages["b"] = page(2, next_page_token: "c")
        pages["c"] = page(4)

        expect(paginator.messages.size).to eq(4)
        expect(calls).to eq([ [ 5, nil ], [ 5, "a" ], [ 2, "b" ], [ 5, "c" ] ])
      end

      # Pins current behaviour: with the offset past the end, the first page is fetched again
      # and returned instead of nothing (GH #371).
      it "stops skipping when the listing ends early" do
        pages[nil] = page(3, next_page_token: "a")

        paginator.messages

        expect(calls).to eq([ [ 5, nil ], [ 5, nil ] ])
      end
    end
  end
end

require "rails_helper"

RSpec.describe Emails::Adapters::ImapSearchCriteria do
  def build(**options) = described_class.new(**options).build

  it "formats dates as day-abbreviated month-year" do
    expect(described_class::IMAP_DATE_FORMAT).to eq("%d-%b-%Y")
  end

  describe "#build" do
    it "matches everything without any filter" do
      expect(build).to eq([ "ALL" ])
    end

    it "ignores a nil query and flag" do
      expect(build(query: nil, flagged: nil, after_date: nil, before_date: nil)).to eq([ "ALL" ])
    end

    it "treats an empty query as no criteria at all" do
      expect(build(query: "")).to eq([ "ALL" ])
    end

    it "adds SINCE from after_date" do
      expect(build(after_date: Date.new(2026, 1, 5))).to eq([ "SINCE", "05-Jan-2026" ])
    end

    it "adds BEFORE from before_date" do
      expect(build(before_date: Time.utc(2026, 3, 31, 23))).to eq([ "BEFORE", "31-Mar-2026" ])
    end

    it "adds FLAGGED when flagged is true" do
      expect(build(flagged: true)).to eq([ "FLAGGED" ])
    end

    it "adds UNFLAGGED when flagged is false" do
      expect(build(flagged: false)).to eq([ "UNFLAGGED" ])
    end

    it "lists the date window, the flag and the query in that order" do
      criteria = build(query: "from:a@b.c", flagged: true, after_date: Date.new(2026, 1, 1), before_date: Date.new(2026, 2, 1))

      expect(criteria).to eq([ "SINCE", "01-Jan-2026", "BEFORE", "01-Feb-2026", "FLAGGED", "FROM", "a@b.c" ])
    end

    it "returns a fresh array on every call" do
      criteria = described_class.new

      expect(criteria.build).not_to equal(criteria.build)
    end

    describe "query prefixes" do
      {
        "from:hr@company.com" => [ "FROM", "hr@company.com" ],
        "to:me@company.com" => [ "TO", "me@company.com" ],
        "subject:interview" => [ "SUBJECT", "interview" ],
        "FROM:hr@company.com" => [ "FROM", "hr@company.com" ],
        "To:me@company.com" => [ "TO", "me@company.com" ],
        "SUBJECT:Interview" => [ "SUBJECT", "Interview" ],
        "from:a:b" => [ "FROM", "a:b" ]
      }.each do |query, expected|
        it "translates #{query.inspect}" do
          expect(build(query: query)).to eq(expected)
        end
      end

      it "treats an empty prefix value as a bare word" do
        expect(build(query: "from:")).to eq([ "TEXT", "from:" ])
      end

      it "only recognises a prefix at the start of the token" do
        expect(build(query: "xfrom:a")).to eq([ "TEXT", "xfrom:a" ])
      end

      it "only recognises a prefix up to the end of the token" do
        expect(build(query: "from:a from:")).to eq([ "FROM", "a", "TEXT", "from:" ])
      end
    end

    describe "date prefixes" do
      it "translates after: with dashes" do
        expect(build(query: "after:2026-01-01")).to eq([ "SINCE", "01-Jan-2026" ])
      end

      it "translates before: with dashes" do
        expect(build(query: "before:2026-03-31")).to eq([ "BEFORE", "31-Mar-2026" ])
      end

      it "translates dates written with slashes" do
        expect(build(query: "after:2026/02/03 before:2026/12/25")).to eq([ "SINCE", "03-Feb-2026", "BEFORE", "25-Dec-2026" ])
      end

      it "translates a mixed separator date" do
        expect(build(query: "after:2026-02/03")).to eq([ "SINCE", "03-Feb-2026" ])
      end

      it "is case-insensitive" do
        expect(build(query: "AFTER:2026-01-01 Before:2026-01-02")).to eq([ "SINCE", "01-Jan-2026", "BEFORE", "02-Jan-2026" ])
      end

      [ "after:2026-1-01", "after:26-01-01", "after:2026-01-011", "after:2026-01", "after:", "before:yesterday", "xafter:2026-01-01" ].each do |token|
        it "keeps #{token.inspect} as a bare word" do
          expect(build(query: token)).to eq([ "TEXT", token ])
        end
      end

      it "raises on an impossible calendar date" do
        expect { build(query: "after:2026-13-45") }.to raise_error(Date::Error)
      end
    end

    describe "status flags" do
      {
        "is:unread" => "UNSEEN",
        "is:read" => "SEEN",
        "is:flagged" => "FLAGGED",
        "IS:UNREAD" => "UNSEEN",
        "Is:Read" => "SEEN",
        "is:Flagged" => "FLAGGED"
      }.each do |query, expected|
        it "translates #{query.inspect}" do
          expect(build(query: query)).to eq([ expected ])
        end
      end

      [ "is:", "is:readx", "is:unreadable", "xis:read", "is:starred" ].each do |token|
        it "keeps #{token.inspect} as a bare word" do
          expect(build(query: token)).to eq([ "TEXT", token ])
        end
      end
    end

    describe "bare words" do
      it "joins them into one TEXT criterion" do
        expect(build(query: "software engineer")).to eq([ "TEXT", "software engineer" ])
      end

      it "splits on any whitespace run" do
        expect(build(query: "software \t engineer\nberlin")).to eq([ "TEXT", "software engineer berlin" ])
      end

      it "puts the TEXT criterion after the structured ones, whatever the word order" do
        expect(build(query: "hello from:a@b.c world is:unread")).to eq([ "FROM", "a@b.c", "UNSEEN", "TEXT", "hello world" ])
      end

      it "keeps the order of the structured tokens" do
        expect(build(query: "to:y subject:x from:z")).to eq([ "TO", "y", "SUBJECT", "x", "FROM", "z" ])
      end

      it "adds no TEXT criterion when every token is structured" do
        expect(build(query: "is:read to:me@x.y")).to eq([ "SEEN", "TO", "me@x.y" ])
      end
    end
  end
end

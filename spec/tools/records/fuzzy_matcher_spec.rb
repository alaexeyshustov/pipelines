require "rails_helper"

RSpec.describe Records::FuzzyMatcher do
  def matches?(query, stored)
    described_class.new(query).matches?(stored)
  end

  it "exposes a 0.5 match threshold" do
    expect(described_class::MATCH_THRESHOLD).to eq(0.5)
  end

  describe "#matches?" do
    {
      "a blank query" => [ "", "anything", false ],
      "a punctuation-only query" => [ "  !!! ", "anything", false ],
      "a blank stored value" => [ "acme", "", false ],
      "upper-case query" => [ "ACME", "acme", true ],
      "upper-case stored value" => [ "acme", "ACME", true ],
      "hyphen vs space" => [ "acme-corp", "acme corp", true ],
      "trailing punctuation vs slash" => [ "acme, corp.", "Acme/Corp", true ],
      "many punctuation marks in a row" => [ "aaaa.bbbb.cccc.dddd", "aaaa", false ],
      "underscore vs space" => [ "a_b", "a b", true ],
      "digits kept" => [ "route 66", "route 66", true ],
      "single digit" => [ "9", "9", true ],
      "digit differing within tolerance" => [ "z0", "z9 zzzzzz", true ],
      "range-edge characters" => [ "azz09", "azz09", true ],
      "different words" => [ "alpha", "omega", false ],
      "word order ignored" => [ "corp acme", "acme corp inc", true ],
      "one deletion" => [ "google", "gogle", true ],
      "one insertion" => [ "google", "gooogle", true ],
      "one substitution" => [ "google", "goggle", true ],
      "two deletions" => [ "google", "gogl", true ],
      "three deletions" => [ "google", "goo", false ],
      "two substitutions" => [ "google", "gxxgle", true ],
      "three substitutions" => [ "google", "gxxxle", false ],
      "different first letter" => [ "cat", "bat", false ],
      "different first letter, long" => [ "abc", "xbc", false ],
      "length gap of two (query shorter)" => [ "ab", "abcd", true ],
      "length gap of three (query shorter)" => [ "ab", "abcde", false ],
      "length gap of two (query longer)" => [ "abcd", "ab", true ],
      "length gap of three (query longer)" => [ "abcde", "ab", false ],
      "single substitution mid-word" => [ "kitten", "kxtten", true ],
      "two substitutions mid-word" => [ "abcdef", "abxdxf", true ],
      "three substitutions mid-word" => [ "abcdef", "abxxxf", false ],
      "swapped inner letters" => [ "abc", "acb", true ],
      "two substitutions, short" => [ "abcd", "adcb", true ],
      "four substitutions" => [ "abcde", "aedcb", false ],
      "two inner deletions" => [ "abcdef", "abdf", true ],
      "two inner insertions" => [ "abdf", "abcdef", true ],
      "four deletions" => [ "abcdef", "ab", false ],
      "four insertions" => [ "ab", "abcdef", false ],
      "two inner substitutions" => [ "abcd", "axyd", true ],
      "three inner substitutions" => [ "abcde", "axyze", false ],
      "1 of 2 words" => [ "alpha beta", "alpha", true ],
      "1 of 3 words" => [ "alpha beta gamma", "alpha", false ],
      "2 of 3 words" => [ "alpha beta gamma", "alpha beta", true ],
      "2 of 4 words" => [ "alpha beta gamma delta", "alpha beta", true ],
      "1 of 4 words" => [ "alpha beta gamma delta", "alpha", false ],
      "repeated stored word counts once" => [ "alpha beta gamma", "alpha alpha alpha", false ]
    }.each do |name, (query, stored, expected)|
      it "returns #{expected} for #{name}" do
        expect(matches?(query, stored)).to be(expected)
      end
    end
  end

  # The helpers are private; the edit distance is exercised directly because matches? only ever feeds it non-empty words.
  describe "#levenshtein" do
    let(:matcher) { described_class.new("x") }

    {
      [ "", "" ] => 0,
      [ "", "abc" ] => 3,
      [ "abc", "" ] => 3,
      [ "abc", "abc" ] => 0,
      [ "kitten", "sitting" ] => 3,
      [ "flaw", "lawn" ] => 2,
      [ "abc", "acb" ] => 2,
      [ "abcd", "ab" ] => 2,
      [ "ab", "abcd" ] => 2,
      [ "a", "b" ] => 1,
      [ "sunday", "saturday" ] => 3,
      [ "intention", "execution" ] => 5
    }.each do |(left, right), distance|
      it "is #{distance} between #{left.inspect} and #{right.inspect}" do
        expect(matcher.send(:levenshtein, left, right)).to eq(distance)
      end
    end
  end

  describe "#levenshtein_row" do
    let(:matcher) { described_class.new("x") }

    it "builds the next dynamic-programming row" do
      expect(matcher.send(:levenshtein_row, "a", 1, [ 0, 1, 2 ], "ab")).to eq([ 1, 0, 1 ])
    end

    it "takes the cheapest of insertion, deletion and substitution on a mismatch" do
      expect(matcher.send(:levenshtein_row, "x", 3, [ 2, 5, 4 ], "ab")).to eq([ 3, 3, 4 ])
      expect(matcher.send(:levenshtein_row, "x", 3, [ 9, 9, 1 ], "ab")).to eq([ 3, 4, 2 ])
    end
  end

  describe "#words_similar?" do
    let(:matcher) { described_class.new("x") }

    it "is true for equal words" do
      expect(matcher.send(:words_similar?, "same", "same")).to be(true)
    end

    it "is false when the first letters differ, however close the words are" do
      expect(matcher.send(:words_similar?, "bat", "cat")).to be(false)
    end

    it "is true for one edit" do
      expect(matcher.send(:words_similar?, "abcd", "abcx")).to be(true)
    end

    it "is true for two edits" do
      expect(matcher.send(:words_similar?, "abcd", "abxy")).to be(true)
    end

    it "is false for three edits" do
      expect(matcher.send(:words_similar?, "abcd", "axyz")).to be(false)
    end
  end

  describe "#normalize_words" do
    let(:matcher) { described_class.new("x") }

    it "downcases, replaces every non-alphanumeric run by a space and splits" do
      expect(matcher.send(:normalize_words, "Hello,World! 42-x_y")).to eq(%w[hello world 42 x y])
    end
  end
end

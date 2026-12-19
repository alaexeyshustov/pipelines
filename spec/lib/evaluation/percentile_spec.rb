require "rails_helper"

RSpec.describe Evaluation::Percentile do
  # Nearest rank: sorted[(p * n).ceil - 1]. Signature assumed: Percentile.call(values, p) with p in 0..1.
  describe ".call" do
    it "returns nil for empty input" do
      expect(described_class.call([], 0.5)).to be_nil
    end

    it "returns the only value of a single-element input for any p" do
      expect([ 0.0, 0.5, 0.95, 1.0 ].map { |p| described_class.call([ 42 ], p) }).to eq([ 42, 42, 42, 42 ])
    end

    it "computes p50 of 1..20 as the 10th value" do
      expect(described_class.call((1..20).to_a, 0.5)).to eq(10)
    end

    it "computes p95 of 1..20 as the 19th value" do
      expect(described_class.call((1..20).to_a, 0.95)).to eq(19)
    end

    it "returns the maximum for p = 1" do
      expect(described_class.call((1..20).to_a, 1.0)).to eq(20)
    end

    it "returns the minimum for p = 0" do
      expect(described_class.call((1..20).to_a, 0.0)).to eq(1)
    end

    it "sorts unsorted input and leaves it untouched" do
      values = [ 9, 1, 7, 3, 5 ]

      expect(described_class.call(values, 0.5)).to eq(5)
      expect(values).to eq([ 9, 1, 7, 3, 5 ])
    end

    it "raises ArgumentError for p outside 0..1" do
      expect { described_class.call([ 1, 2 ], 1.01) }.to raise_error(ArgumentError)
      expect { described_class.call([ 1, 2 ], -0.1) }.to raise_error(ArgumentError)
    end
  end
end

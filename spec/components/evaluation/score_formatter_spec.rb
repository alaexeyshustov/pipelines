require "rails_helper"

RSpec.describe Evaluation::ScoreFormatter do
  it "formats fractions as percentages" do
    expect(described_class.percent(0.875)).to eq("88%")
    expect(described_class.percent(0.875, digits: 1)).to eq("87.5%")
    expect(described_class.percent(nil)).to eq("—")
  end

  it "formats deltas as percentage points" do
    expect(described_class.points(0.05)).to eq("+5.0 pts")
    expect(described_class.points(-0.125)).to eq("-12.5 pts")
    expect(described_class.points(nil)).to eq("—")
  end

  it "formats cost and token counts" do
    expect(described_class.cost(BigDecimal("0.5"))).to eq("$0.5000")
    expect(described_class.tokens(1_234_567)).to eq("1,234,567")
  end

  describe ".cost precision" do
    # Rule: at or above $0.01, 4 decimals ("$0.0400"); below $0.01 and above zero, 6 decimals ("$0.000030"); zero "$0.0000".
    it "shows 6 decimals below one cent so small costs are not rounded to zero" do
      expect(described_class.cost(BigDecimal("0.00003"))).to eq("$0.000030")
      expect(described_class.cost(BigDecimal("0.0099"))).to eq("$0.009900")
    end

    it "keeps 4 decimals from one cent up" do
      expect(described_class.cost(BigDecimal("0.01"))).to eq("$0.0100")
      expect(described_class.cost(BigDecimal("0.04"))).to eq("$0.0400")
    end

    it "shows zero as $0.0000" do
      expect(described_class.cost(0)).to eq("$0.0000")
    end
  end

  describe ".latency" do
    it "formats below one second in whole ms" do
      expect(described_class.latency(850)).to eq("850 ms")
      expect(described_class.latency(999.4)).to eq("999 ms")
    end

    it "switches to seconds at exactly 1000 ms" do
      expect(described_class.latency(1000)).to eq("1.0 s")
      expect(described_class.latency(1234)).to eq("1.2 s")
    end

    it "rounds before choosing the unit" do
      expect(described_class.latency(999.5)).to eq("1.0 s")
      expect(described_class.latency(0)).to eq("0 ms")
      expect(described_class.latency(1049)).to eq("1.0 s")
    end

    it "shows a dash for nil" do
      expect(described_class.latency(nil)).to eq("—")
    end
  end

  describe ".latency_delta" do
    it "signs positive, negative and zero deltas" do
      expect(described_class.latency_delta(350)).to eq("+350 ms")
      expect(described_class.latency_delta(-1200)).to eq("-1.2 s")
      expect(described_class.latency_delta(0)).to eq("+0 ms")
    end

    it "switches unit at 1000 ms for positive deltas" do
      expect([ 999, 1000 ].map { |ms| described_class.latency_delta(ms) }).to eq([ "+999 ms", "+1.0 s" ])
    end

    it "switches unit at 1000 ms for negative deltas" do
      expect([ -999, -1000 ].map { |ms| described_class.latency_delta(ms) }).to eq([ "-999 ms", "-1.0 s" ])
    end

    it "shows a dash for nil" do
      expect(described_class.latency_delta(nil)).to eq("—")
    end
  end
end

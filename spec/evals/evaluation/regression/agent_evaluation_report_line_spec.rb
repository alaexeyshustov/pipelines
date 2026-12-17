require "rails_helper"
require_relative "../../support/agent_evaluation"

RSpec.describe Evaluation::Regression::AgentEvaluation, ".report_line" do
  let(:total) { BigDecimal("0.0123") }
  let(:agent) do
    tokens = Struct.new(:input, :output).new(1200, 340)
    cost = Struct.new(:total).new(total)
    Struct.new(:tokens, :cost).new(tokens, cost)
  end

  it "prints the case, agent cost, input/output tokens and agent time on one line" do
    line = described_class.report_line(name: "sample-1", agent: agent, seconds: 0.85)

    expect(line).to include("sample-1", "$0.0123", "1,200 in / 340 out", "850 ms")
    expect(line).not_to include("\n")
  end

  context "when the cost is below one cent" do
    let(:total) { BigDecimal("0.00003") }

    it "keeps enough precision to be non-zero" do
      expect(described_class.report_line(name: "sample-1", agent: agent, seconds: 1)).to include("agent cost $0.000030,")
    end
  end

  context "when the cost is unpriced" do
    let(:total) { nil }

    it "shows an em dash for the cost" do
      expect(described_class.report_line(name: "sample-1", agent: agent, seconds: 1.5)).to include("—", "1.5 s")
    end
  end

  it "shows an em dash when the case has no recorded duration" do
    expect(described_class.report_line(name: "sample-1", agent: agent, seconds: nil)).to end_with("time —")
  end
end

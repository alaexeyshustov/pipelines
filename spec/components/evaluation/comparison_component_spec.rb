require "rails_helper"

RSpec.describe Evaluation::ComparisonComponent, type: :component do
  subject(:rendered) { render_inline(component) }

  let(:result) do
    Evaluation::Comparison::ComparisonResult.new(
      baseline_score: 0.6,
      candidate_score: 0.8,
      baseline_metrics: { "clarity" => 0.6, "accuracy" => 0.6 },
      candidate_metrics: { "clarity" => 0.9, "accuracy" => 0.7 },
      metric_deltas: { "clarity" => 0.3, "accuracy" => 0.1 },
      overall_delta: 0.2
    )
  end

  let(:baseline) { build(:evaluation_experiment, name: "baseline") }
  let(:candidate) { build(:evaluation_experiment, name: "candidate") }
  let(:component) { described_class.new(result: result, baseline_experiment: baseline, candidate_experiment: candidate) }

  it "renders metric names" do
    expect(rendered.text).to include("clarity")
    expect(rendered.text).to include("accuracy")
  end

  it "renders baseline and candidate scores" do
    expect(rendered.text).to include("60%")
    expect(rendered.text).to include("80%")
  end

  it "renders overall delta" do
    expect(rendered.text).to include("+20.0 pts")
  end

  it "renders per-metric deltas" do
    expect(rendered.text).to include("+30.0 pts")
    expect(rendered.text).to include("+10.0 pts")
  end

  it "applies green class for positive deltas" do
    expect(rendered.css(".text-green-600")).to be_present
  end

  context "with negative delta" do
    let(:result) do
      Evaluation::Comparison::ComparisonResult.new(
        baseline_score: 0.8,
        candidate_score: 0.6,
        baseline_metrics: { "clarity" => 0.8 },
        candidate_metrics: { "clarity" => 0.6 },
        metric_deltas: { "clarity" => -0.2 },
        overall_delta: -0.2
      )
    end

    it "applies red class for negative deltas" do
      expect(rendered.css(".text-red-600")).to be_present
    end

    it "formats negative delta with minus sign" do
      expect(rendered.text).to include("-20.0 pts")
    end
  end

  context "with nil score" do
    let(:result) do
      Evaluation::Comparison::ComparisonResult.new(
        baseline_score: nil,
        candidate_score: nil,
        baseline_metrics: {},
        candidate_metrics: {},
        metric_deltas: {},
        overall_delta: nil
      )
    end

    it "renders em dash for nil scores" do
      expect(rendered.text).to include("—")
    end
  end

  describe "measurements" do
    let(:result) do
      Evaluation::Comparison::ComparisonResult.new(
        baseline_score: nil, candidate_score: nil, baseline_metrics: {}, candidate_metrics: {},
        metric_deltas: {}, overall_delta: nil
      )
    end
    let(:fields) { %i[p50_ms p95_ms total_cost mean_cost measured_count cost_partial] }
    let(:measurement_class) { Data.define(*fields) }
    let(:empty) do
      measurement_class.new(p50_ms: nil, p95_ms: nil, total_cost: nil, mean_cost: nil, measured_count: 0, cost_partial: false)
    end
    let(:baseline_measurements) do
      measurement_class.new(p50_ms: 850, p95_ms: 1900, total_cost: BigDecimal("0.04"), mean_cost: BigDecimal("0.02"),
                            measured_count: 2, cost_partial: false)
    end
    let(:candidate_measurements) do
      measurement_class.new(p50_ms: 1200, p95_ms: 2500, total_cost: BigDecimal("0.06"), mean_cost: BigDecimal("0.03"),
                            measured_count: 2, cost_partial: false)
    end
    let(:component) do
      described_class.new(result: result, baseline_experiment: baseline, candidate_experiment: candidate,
                          baseline_measurements: baseline_measurements, candidate_measurements: candidate_measurements)
    end

    it "shows both latencies and the p50 delta" do
      expect(rendered.text).to include("Latency p50 / p95", "850 ms / 1.9 s", "1.2 s / 2.5 s", "+350 ms")
    end

    it "shows the delta even when the experiments ran on different models" do
      allow(baseline).to receive(:runner_model).and_return("gpt-5.4")
      allow(candidate).to receive(:runner_model).and_return("mistral-large-latest")

      expect(rendered.text).to include("+350 ms")
    end

    it "shows the agent cost side by side without a delta" do
      expect(rendered.text).to include("Agent cost", "$0.0400", "$0.0600")
      expect(rendered.text).not_to match(/[+-]\$/)
    end

    context "when a side has unpriced samples" do
      let(:candidate_measurements) do
        measurement_class.new(p50_ms: 1200, p95_ms: 2500, total_cost: BigDecimal("0.06"), mean_cost: BigDecimal("0.06"),
                              measured_count: 2, cost_partial: true)
      end

      it "marks only that side's agent cost as partial" do
        expect(rendered.text).to include("$0.0600 (partial)").and include("$0.0400")
        expect(rendered.text.scan("(partial)").size).to eq(1)
      end
    end

    context "when a side has measured latency but no priced sample" do
      let(:candidate_measurements) do
        measurement_class.new(p50_ms: 1200, p95_ms: 2500, total_cost: nil, mean_cost: nil, measured_count: 2, cost_partial: true)
      end

      it "shows the latency but an em dash for its cost" do
        expect(rendered.text).to include("1.2 s / 2.5 s", "$0.0400", Evaluation::ScoreFormatter::PLACEHOLDER)
        expect(rendered.text).not_to include("$0.0600")
      end
    end

    it "applies no pass/fail colours to latency or cost" do
      expect(rendered.css(".text-green-600, .text-red-600")).to be_empty
    end

    context "when the baseline has no measurements" do
      let(:baseline_measurements) { empty }

      it "shows em dashes for the baseline and for the delta" do
        expect(rendered.text).to include("1.2 s / 2.5 s", "$0.0600", "—")
        expect(rendered.text).not_to include("+350 ms")
      end
    end

    context "when the candidate has no measurements" do
      let(:candidate_measurements) { empty }

      it "shows the baseline and em dashes for the rest" do
        expect(rendered.text).to include("850 ms / 1.9 s", "$0.0400", "—")
      end
    end

    context "when neither side has measurements" do
      let(:baseline_measurements) { empty }
      let(:candidate_measurements) { empty }

      it "renders without error" do
        expect(rendered.text).to include("—")
      end
    end
  end
end

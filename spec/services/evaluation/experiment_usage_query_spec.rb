require "rails_helper"

RSpec.describe Evaluation::ExperimentUsageQuery do
  let(:experiment) { create(:evaluation_experiment) }
  let(:other) { create(:evaluation_experiment) }

  def usage(owner, attrs = {})
    RubyLLM::ActiveRecord::Usage.create!({ operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded",
                                           input_tokens: 100, output_tokens: 50, total_cost: 0.01, owner: owner }.merge(attrs))
  end

  it "sums tokens, cost and calls per experiment and counts models" do
    usage(experiment)
    usage(experiment, model: "mistral-large-latest", input_tokens: 10, output_tokens: 5, total_cost: 0.002)
    usage(other, total_cost: 1)

    result = described_class.call(experiment_ids: [ experiment.id, other.id ]).by_experiment

    expect(result[experiment.id]).to have_attributes(
      input_tokens: 110, output_tokens: 55, total_tokens: 165, calls: 2, cost: BigDecimal("0.012"),
      models: { "gpt-5.4" => 1, "mistral-large-latest" => 1 }
    )
    expect(result[other.id].cost).to eq(1)
  end

  it "ignores failed attempts, other owners and unpriced rows' cost" do
    usage(experiment, status: "failed")
    usage(experiment, total_cost: nil)
    usage(nil)

    expect(described_class.call(experiment_ids: [ experiment.id ]).by_experiment[experiment.id])
      .to have_attributes(calls: 1, cost: 0, input_tokens: 100)
  end

  it "returns an empty usage for experiments without rows" do
    expect(described_class.call(experiment_ids: [ experiment.id ]).by_experiment[experiment.id]).to eq(described_class::EMPTY)
  end

  describe "Usage" do
    it "requires judge_cost" do
      expect do
        described_class::Usage.new(input_tokens: 0, output_tokens: 0, total_tokens: 0, cache_read_tokens: 0,
                                   cost: BigDecimal("0"), calls: 0, models: {})
      end.to raise_error(ArgumentError, /judge_cost/)
    end
  end

  describe "judge_cost" do
    it "sums only succeeded judgment rows owned by the experiment, leaving the total cost to all rows" do
      usage(experiment, operation: "judgment", total_cost: 0.004)
      usage(experiment, operation: "judgment", total_cost: 0.006)
      usage(experiment, operation: "judgment", total_cost: 1, status: "failed")
      usage(experiment, total_cost: 0.5) # prompt improver: in the total only
      usage(experiment, total_cost: 0.01)
      usage(other, operation: "judgment", total_cost: 2)

      result = described_class.call(experiment_ids: [ experiment.id, other.id ]).by_experiment

      expect(result[experiment.id]).to have_attributes(judge_cost: BigDecimal("0.01"), cost: BigDecimal("0.52"), calls: 4)
      expect(result[other.id].judge_cost).to eq(2)
    end

    it "is zero for an experiment with usage but no judgment rows" do
      usage(experiment)
      usage(experiment, operation: "judgment", total_cost: nil)

      expect(described_class.call(experiment_ids: [ experiment.id ]).by_experiment[experiment.id].judge_cost).to eq(0)
    end

    it "is zero on EMPTY" do
      expect(described_class::EMPTY.judge_cost).to eq(0)
    end
  end
end

require "rails_helper"

RSpec.describe Orchestration::PipelineRunUsageQuery do
  let(:pipeline) { create(:orchestration_pipeline) }
  let(:step_a)   { create(:orchestration_step, pipeline:, name: "fetch", position: 1) }
  let(:step_b)   { create(:orchestration_step, pipeline:, name: "classify", position: 2) }
  let(:run)      { create(:orchestration_pipeline_run, pipeline:, status: "completed") }
  let(:other)    { create(:orchestration_pipeline_run, pipeline:, status: "completed") }

  def usage(run, step, attrs = {})
    RubyLLM::ActiveRecord::Usage.create!(
      { operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded", input_tokens: 100, output_tokens: 50,
        total_cost: 0.01, workflow_id: Orchestration::UsageWorkflow.run_id(run),
        workflow_step_id: step && Orchestration::UsageWorkflow.step_id(step) }.merge(attrs)
    )
  end

  def call(*runs) = described_class.call(run_ids: runs.map(&:id))

  it "sums tokens, cost and calls per run" do
    usage(run, step_a)
    usage(run, step_b, input_tokens: 10, output_tokens: 5, total_cost: 0.002)
    usage(other, step_a, total_cost: 1)

    by_run = call(run, other).by_run

    expect(by_run[run.id]).to have_attributes(input_tokens: 110, output_tokens: 55, total_tokens: 165, calls: 2,
                                              cost: BigDecimal("0.012"))
    expect(by_run[other.id]).to have_attributes(calls: 1, cost: 1)
  end

  it "splits a run's usage per step, keyed by [run id, step id], when two runs share the pipeline's steps" do
    usage(run, step_a)
    usage(run, step_a, total_cost: 0.02)
    usage(run, step_b, total_cost: 0.5)
    usage(other, step_a, total_cost: 3)

    by_step = call(run, other).by_step

    expect(by_step.slice(*[ run, other ].product([ step_a, step_b ]).map { |r, s| [ r.id, "step-#{s.id}" ] }).transform_values(&:cost))
      .to eq([ run.id, "step-#{step_a.id}" ] => BigDecimal("0.03"), [ run.id, "step-#{step_b.id}" ] => BigDecimal("0.5"),
              [ other.id, "step-#{step_a.id}" ] => 3)
    expect(by_step[[ run.id, "step-#{step_a.id}" ]].calls).to eq(2)
  end

  it "counts rows without a step in the run total only" do
    usage(run, step_a)
    usage(run, nil, total_cost: 0.5)

    result = call(run)

    expect(result.by_run[run.id]).to have_attributes(calls: 2, cost: BigDecimal("0.51"))
    expect(result.by_step.keys).to eq([ [ run.id, "step-#{step_a.id}" ] ])
  end

  it "maps runs and steps without usage to EMPTY", :aggregate_failures do
    usage(run, step_a)

    result = call(run, other)

    expect(result.by_run[other.id]).to eq(described_class::EMPTY)
    expect(result.by_step[[ run.id, "step-#{step_b.id}" ]]).to eq(described_class::EMPTY)
    expect(result.by_step[[ other.id, "step-#{step_a.id}" ]]).to eq(described_class::EMPTY)
  end

  it "counts only succeeded attempts and treats unpriced rows as tokens without cost" do
    usage(run, step_a, status: "failed", total_cost: 9)
    usage(run, step_a, status: "pending", total_cost: 9)
    usage(run, step_a, status: "cancelled", total_cost: 9)
    usage(run, step_a, total_cost: nil)

    expect(call(run).by_run[run.id]).to have_attributes(calls: 1, cost: 0, input_tokens: 100)
    expect(call(run).by_step[[ run.id, "step-#{step_a.id}" ]]).to have_attributes(calls: 1, cost: 0)
  end

  it "ignores rows of other workflows and ownerless rows" do
    usage(run, step_a, workflow_id: "pipeline-run-#{run.id}0")
    usage(run, step_a, workflow_id: nil)
    usage(run, step_a, workflow_id: "something-else")

    expect(call(run).by_run[run.id]).to eq(described_class::EMPTY)
  end

  it "ignores usage of runs that were not asked for, in both maps", :aggregate_failures do
    usage(run, step_a)
    usage(other, step_a, total_cost: 5)

    result = call(run)

    expect(result.by_run.keys).to eq([ run.id ])
    expect(result.by_step.keys).to eq([ [ run.id, "step-#{step_a.id}" ] ])
  end

  it "accepts a single run id" do
    usage(run, step_a)

    expect(described_class.call(run_ids: run.id).by_run[run.id].calls).to eq(1)
  end

  it "sums every field exactly, with total_tokens as input plus output", :aggregate_failures do
    usage(run, step_a, input_tokens: 1000, output_tokens: 20, total_cost: 0.1)
    usage(run, step_a, input_tokens: 7, output_tokens: 300, total_cost: 0.2)
    usage(run, step_a, input_tokens: 0, output_tokens: 0, total_cost: 0.3)

    result = call(run)

    expect(result.by_run[run.id]).to eq(
      described_class::Usage.new(input_tokens: 1007, output_tokens: 320, total_tokens: 1327, cost: BigDecimal("0.6"), calls: 3)
    )
    expect(result.by_step[[ run.id, "step-#{step_a.id}" ]]).to eq(result.by_run[run.id])
  end

  it "issues as many queries for many runs as for one", :aggregate_failures do
    runs = Array.new(4) { create(:orchestration_pipeline_run, pipeline:, status: "completed") }
    runs.each { |r| usage(r, step_a) }
    count = lambda do |*targets|
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("ruby_llm_usages") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { call(*targets) }
      queries.size
    end

    expect(count.call(*runs)).to eq(count.call(runs.first))
    expect(call(*runs).by_run.values.map(&:calls)).to eq([ 1 ] * 4)
  end

  it "returns empty results for no run ids" do
    result = described_class.call(run_ids: [])

    expect(result.by_run[1]).to eq(described_class::EMPTY)
    expect(result.by_step[[ 1, "step-1" ]]).to eq(described_class::EMPTY)
  end

  describe "Usage labels" do
    def usage_with(**attrs) = described_class::Usage.new(**described_class::EMPTY.to_h, **attrs)

    describe "#cost_label" do
      it "is a placeholder when there were no calls" do
        expect(described_class::EMPTY.cost_label).to eq("—")
      end

      it "formats the cost when there were calls" do
        expect(usage_with(calls: 2, cost: BigDecimal("0.0246")).cost_label).to eq("$0.0246")
      end

      it "shows $0.0000 for calls to a model without pricing" do
        expect(usage_with(calls: 1, cost: BigDecimal("0")).cost_label).to eq("$0.0000")
      end
    end

    describe "#tokens_label" do
      it "is a placeholder when there were no calls" do
        expect(described_class::EMPTY.tokens_label).to eq("—")
      end

      it "formats input and output tokens" do
        usage = usage_with(calls: 1, input_tokens: 2000, output_tokens: 500, total_tokens: 2500)

        expect(usage.tokens_label).to eq("2,000 in / 500 out")
      end
    end
  end
end

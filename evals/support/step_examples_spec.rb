require "rails_helper"
require_relative "rspec"

RSpec.describe Evals::Support::StepExamples do
  let(:evaluation) do
    run_class = Data.define(:value) { include Evals::Support::Run }
    Class.new(Evals::Support::StepEvaluation) do
      evaluator false
      dataset { [ RubyLLM::Evaluation::Case.new(name: "demo", inputs: {}) ] }

      define_singleton_method(:name) { "DemoEvaluation" }
      define_method(:perform) { |_input| raise "provider down" if self.class.mode == :error; run_class.new(value: self.class.mode) }
      define_method(:assertions) { assert result.value == :good, "value is not good" }

      singleton_class.attr_accessor :mode
    end
  end

  around do |example|
    Dir.mktmpdir do |dir|
      previous = Evals::Support.runs_root
      Evals::Support.runs_root = Pathname(dir)
      example.run
    ensure
      Evals::Support.runs_root = previous
    end
  end

  def statuses(mode)
    evaluation.mode = mode
    described_class.run(evaluation, evaluation.cases.first).map(&:status)
  end

  it "accepts a passing trial" do
    expect(statuses(:good)).to eq([ :passed ])
    expect(described_class::OK).to include(:passed, :measured)
  end

  it "rejects a failed assertion and an error" do
    expect(statuses(:bad)).to eq([ :failed ])
    expect(statuses(:error)).to eq([ :error ])
    expect(described_class::OK).not_to include(:failed, :error)
  end

  it "writes report.json and artifact.json under runs_root" do
    statuses(:good)

    expect(Evals::Support.runs_root.glob("demo/*/{report,artifact}.json").map { _1.basename.to_s }).to match_array(%w[artifact.json report.json])
  end
end

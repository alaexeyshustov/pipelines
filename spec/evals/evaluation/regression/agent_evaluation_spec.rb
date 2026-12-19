require "rails_helper"
require_relative "../../support/agent_evaluation"

# Non-live specs for the gate's helpers (the live gate itself is :eval-tagged, see docs/evals.md).
RSpec.describe Evaluation::Regression::AgentEvaluation do
  let(:chat) { stub_const("FakeGateChat", Struct.new(:asked) { def ask(message) = (self.asked = message) }).new }
  let(:evaluation_class) do
    builder = Struct.new(:chat) { def with_tools(_tools) = chat }.new(chat)
    stub_const("FakeGateAgent", Class.new { define_singleton_method(:new) { builder } })
    stub_const("FakeGateEvaluation", Class.new(described_class) { agent FakeGateAgent })
  end
  let(:input) { { "emails" => [ { "id" => "m1" } ] } }

  describe "#perform" do
    before do
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(10.0, 12.5)
    end

    it "returns the agent after asking it the JSON input" do
      expect(evaluation_class.new.perform(input)).to equal(chat)
      expect(chat.asked).to eq(JSON.generate(input))
    end

    it "records the seconds agent.ask took, measured on the monotonic clock, keyed by the case input" do
      evaluation_class.new.perform(input)

      expect(evaluation_class.agent_durations).to eq(input => 2.5)
    end

    it "keeps durations per evaluation class" do
      evaluation_class.new.perform(input)

      expect(described_class.agent_durations).to be_empty
    end
  end
end

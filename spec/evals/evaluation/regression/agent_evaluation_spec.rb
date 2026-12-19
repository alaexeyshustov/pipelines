require "rails_helper"
require_relative "../../support/agent_evaluation"

# Non-live specs for the gate's helpers (the live gate itself is :eval-tagged, see docs/evals.md).
RSpec.describe Evaluation::Regression::AgentEvaluation do
  let(:chat) { stub_const("FakeGateChat", Struct.new(:asked) { def ask(message) = (self.asked = message) }).new }
  let(:evaluation_class) do
    builder = Struct.new(:chat) { def with_tools(_tools) = chat }.new(chat)
    stub_const("FakeGateAgent", Class.new do
      define_singleton_method(:new) { builder }
      define_singleton_method(:model) { { model: "m:1" } }
    end)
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

  describe "cassettes" do
    let(:golden_entries) do
      [ { input: { "emails" => [ { "id" => "a" } ] } },
        { input: { "emails" => [ { "id" => "b" } ] }, expected_tool_calls: [ { "name" => "search" } ] } ]
    end
    let(:test_cases) { evaluation_class.tap { |klass| klass.golden(golden_entries) }.cases }


    it "does not record a cassette when the request errors" do
      expect(described_class::CASSETTE_OPTIONS)
        .to eq(record: :once, match_requests_on: %i[method uri body], record_on_error: false)
    end

    describe ".discard_failed_cassette!" do
      it "marks the current cassette as failed so VCR does not save it" do
        cassette = VCR.insert_cassette("discard_failed_probe")

        described_class.discard_failed_cassette!

        expect(cassette).to be_run_failed
      ensure
        VCR.eject_cassette(skip_no_unused_interactions_assertion: true)
      end

      it "does nothing without a current cassette" do
        expect { described_class.discard_failed_cassette! }.not_to raise_error
      end
    end

    it "names a cassette evals/<agent>/<content key>-<model>, sanitizing the model" do
      test_case = test_cases.first
      key = Evaluation::ContentKey.call(input: test_case.inputs,
                                        expected_tool_calls: test_case.metadata[:expected_tool_calls])

      expect(evaluation_class.cassette_name(test_case)).to eq("evals/fake_gate_agent/#{key}-m_1")
    end

    it "replaces characters outside [A-Za-z0-9._-] in the model and keeps the rest" do
      allow(evaluation_class.agent_class).to receive(:model).and_return({ model: "openai/gpt-4.1:mini_v-2" })

      expect(evaluation_class.cassette_name(test_cases.first)).to end_with("-openai_gpt-4.1_mini_v-2")
    end

    it "gives the same input a different name when its expected calls differ" do
      base = test_cases.first
      shape = Struct.new(:inputs, :metadata)
      with_calls = shape.new(base.inputs, { expected_tool_calls: [ { "name" => "search" } ] })

      expect(evaluation_class.cassette_name(with_calls)).not_to eq(evaluation_class.cassette_name(test_cases.first))
    end

    it "gives different inputs different names" do
      names = test_cases.map { |test_case| evaluation_class.cassette_name(test_case) }

      expect(names.uniq.size).to eq(2)
    end

    it "lists a name for every case" do
      expected = test_cases.map { |test_case| evaluation_class.cassette_name(test_case) }

      expect(evaluation_class.cassette_names).to match_array(expected)
    end
  end
end

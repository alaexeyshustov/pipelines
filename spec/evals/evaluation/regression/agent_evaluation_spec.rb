require "rails_helper"
require_relative "../../support/agent_evaluation"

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

  describe ".golden_file" do
    let(:tmp_dir) { Pathname(Dir.mktmpdir("gate", Rails.root.join("tmp").to_s)) }
    let(:header) do
      { "agent_name" => "FakeGateAgent", "name" => "golden", "format" => "evaluation_dataset", "version" => 1 }
    end
    let(:samples) do
      [ { "input" => { "emails" => [ { "id" => "a" } ] } },
        { "input" => { "emails" => [ { "id" => "b" } ] }, "expected_tool_calls" => [ { "name" => "search" } ] } ]
    end
    let(:written) { Evaluation::DatasetFile.parse(Evaluation::DatasetFile.dump(header:, samples:)).samples }

    def write_file(file_header = header)
      path = tmp_dir.join("golden.jsonl")
      path.write(Evaluation::DatasetFile.dump(header: file_header, samples:))
      path.relative_path_from(Rails.root).to_s
    end

    after { FileUtils.remove_entry(tmp_dir) }

    it "builds one native case per file sample, in file order, with ids index + 1" do
      evaluation_class.golden_file(write_file)

      cases = evaluation_class.cases
      expect(cases.map(&:name)).to eq(%w[sample-1 sample-2])
      expect(cases.map(&:inputs)).to eq(written.pluck("input"))
      expect(cases.map { |test_case| test_case.metadata[:expected_tool_calls] })
        .to eq(written.pluck("expected_tool_calls"))
    end

    it "marks the evaluation as having a dataset" do
      evaluation_class.golden_file(write_file)

      expect(evaluation_class).to be_dataset
    end

    it "builds cases through DatasetCases.case_for" do
      allow(Evaluation::DatasetCases).to receive(:case_for).and_call_original
      evaluation_class.golden_file(write_file)

      evaluation_class.cases

      expect(Evaluation::DatasetCases).to have_received(:case_for)
        .with(id: 1, input: written.first["input"], expected_tool_calls: written.first["expected_tool_calls"])
    end

    it "refuses a header agent that differs from the agent class" do
      evaluation_class.golden_file(write_file(header.merge("agent_name" => "OtherAgent")))

      expect { evaluation_class.cases }
        .to raise_error(Evaluation::DatasetFile::Error, /OtherAgent.*FakeGateAgent|FakeGateAgent.*OtherAgent/)
    end

    it "refuses a missing file" do
      evaluation_class.golden_file("tmp/does_not_exist/golden.jsonl")

      expect { evaluation_class.cases }.to raise_error(Evaluation::DatasetFile::Error, /not found/)
    end

    it "does not define the inline golden DSL any more" do
      expect(described_class).not_to respond_to(:golden)
    end
  end

  describe "cassettes" do
    let(:tmp_dir) { Pathname(Dir.mktmpdir("gate", Rails.root.join("tmp").to_s)) }
    let(:test_cases) do
      header = { "agent_name" => "FakeGateAgent", "name" => "golden", "format" => "evaluation_dataset", "version" => 1 }
      samples = [ { "input" => { "emails" => [ { "id" => "a" } ] } },
                  { "input" => { "emails" => [ { "id" => "b" } ] }, "expected_tool_calls" => [ { "name" => "search" } ] } ]
      path = tmp_dir.join("golden.jsonl")
      path.write(Evaluation::DatasetFile.dump(header:, samples:))
      evaluation_class.golden_file(path.relative_path_from(Rails.root).to_s)
      evaluation_class.cases
    end

    after { FileUtils.remove_entry(tmp_dir) }

    describe ".cassette_options" do
      def with_ci(value)
        original = ENV.fetch("CI", nil)
        value.nil? ? ENV.delete("CI") : ENV["CI"] = value
        yield
      ensure
        original.nil? ? ENV.delete("CI") : ENV["CI"] = original
      end

      it "records once locally and does not record on errors" do
        with_ci(nil) do
          expect(described_class.cassette_options)
            .to eq(record: :once, match_requests_on: %i[method uri body], record_on_error: false)
        end
      end

      it "never records under CI" do
        with_ci("1") do
          expect(described_class.cassette_options)
            .to eq(record: :none, match_requests_on: %i[method uri body], record_on_error: false)
        end
      end

      it "no longer defines the CASSETTE_OPTIONS constant" do
        expect(described_class.const_defined?(:CASSETTE_OPTIONS)).to be(false)
      end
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

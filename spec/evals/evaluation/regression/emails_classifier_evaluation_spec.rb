require "rails_helper"
require_relative "emails_classifier_evaluation"

RSpec.describe Evaluation::Regression::EmailsClassifierEvaluation do
  describe "golden dataset" do
    it "loads native cases without calling the API" do
      cases = described_class.cases

      expect(cases).to all(be_a(RubyLLM::Evaluation::Case))
      expect(cases.map(&:name).uniq.size).to eq(cases.size)
    end

    it "builds the agent without tools" do
      expect(described_class.build_agent.tools).to be_empty
    end
  end

  # Live regression gate: needs real credentials, so it is skipped unless EVALS=1 (see docs/evals.md).
  describe "regression gate", :eval, vcr: { cassette_name: "evals/emails_classifier" } do
    # One example per case (what RubyLLM::Evaluation::RSpec.evaluates defines), plus a log line with the agent's
    # cost, tokens and time. Those numbers are reported, never asserted.
    described_class.cases.each do |test_case|
      it("#{described_class.name}: #{test_case.name}") do
        report = described_class.run(dataset: [ test_case ])
        agent = report.trials.first&.result
        if agent
          line = described_class.report_line(name: test_case.name, agent: agent,
                                             seconds: described_class.agent_durations[test_case.inputs])
          RSpec.configuration.reporter.message(line)
        end

        expect(report).to be_passed, report.to_s
      end
    end
  end
end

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

  describe "gate cassettes" do
    it "names one unique cassette per case under evals/emails_classifier/" do
      names = described_class.cases.map { |test_case| described_class.cassette_name(test_case) }

      expect(names.uniq.size).to eq(3)
      expect(names).to all(start_with("evals/emails_classifier/"))
    end

    it "has the 3 golden cases, named sample-N in content key order" do
      expect(described_class.cases.map(&:name)).to eq(%w[sample-1 sample-2 sample-3])
    end

    it "reuses the cassettes already recorded for the golden cases" do
      expect(described_class.cassette_names).to eq(
        %w[71d1fbabaaec12b3fd1c1c44dc5408c3e70381605a9c5fe0a7053f983b3f1f95
           91e732b5f80319ef57e1494e8163798c49c1c5648df842cfe014eb3b29a7acdc
           d333112b88d36c777eb04aee886070a6c46a9a216de4a3381607a335e3a973c7]
          .map { |key| "evals/emails_classifier/#{key}-mistral-large-latest" }
      )
    end

    it "has a recorded cassette file for every case" do
      files = described_class.cassette_names.map { |name| Rails.root.join("spec/cassettes/#{name}.yml") }

      expect(files).to all(exist)
    end

    it "loads its cases from the tracked golden file" do
      parsed = Evaluation::DatasetFile.parse(Rails.root.join("evals/datasets/emails_classifier/golden.jsonl").read)

      expect(described_class.cases.map(&:inputs)).to eq(parsed.samples.pluck("input"))
    end
  end

  describe "regression gate", :eval do
    def report_cost(test_case, report)
      agent = report.trials.first&.result
      return unless agent

      line = described_class.report_line(name: test_case.name, agent: agent,
                                         seconds: described_class.agent_durations[test_case.inputs])
      RSpec.configuration.reporter.message(line)
    end

    described_class.cases.each do |test_case|
      it("#{described_class.name}: #{test_case.name}") do
        VCR.use_cassette(described_class.cassette_name(test_case), **described_class.cassette_options) do
          report = described_class.run(dataset: [ test_case ])
          report_cost(test_case, report)
          described_class.discard_failed_cassette! unless report.passed?
          expect(report).to be_passed, report.to_s
        end
      end
    end
  end
end

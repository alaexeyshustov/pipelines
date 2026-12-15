require "rails_helper"
require_relative "evaluation"
require_relative "../../support/rspec"
require_relative "../../support/vcr"

RSpec.describe Evals::Documents::TagsMisleadingFilename::Evaluation do
  extend Evals::Support::StepExamples

  describe ".metrics" do
    def metrics(kept_tags, subtags, probabilities)
      described_class.metrics(kept_tags:, subtags:, probabilities:, threshold: 0.35)
    end

    it "scores the expected outcome" do
      result = metrics([ "job_application" ], { "job_application" => "interview_invite" },
                       { "job_application" => 0.85, "finance" => 0.25, "subscription" => 0.05 })

      expect(result).to include(expected_tags_match: 1, subtag_correct: "exact", filename_ignored: 1)
      expect(result[:margin_expected]).to be_within(1e-9).of(0.5)
      expect(result[:margin_other]).to be_within(1e-9).of(-0.1)
    end

    it "flags a kept finance tag as following the filename" do
      result = metrics([ "job_application", "finance" ], { "job_application" => "interview_invite", "finance" => nil },
                       { "job_application" => 0.85, "finance" => 0.6 })

      expect(result).to include(expected_tags_match: 0, filename_ignored: 0)
    end

    it "flags the invoice subtag and tells a wrong subtag from none" do
      wrong = metrics([ "job_application" ], { "job_application" => "invoice" }, { "job_application" => 0.85 })
      none = metrics([ "job_application" ], { "job_application" => nil }, { "job_application" => 0.85 })

      expect([ wrong[:subtag_correct], wrong[:filename_ignored], none[:subtag_correct], none[:filename_ignored] ]).to eq([ "wrong", 0, "none", 1 ])
    end
  end

  it "finds job_application/interview_invite in the seeds" do
    Tag.seed_defaults!

    expect(Subtag.joins(:tag).where(tags: { name: "job_application" }, name: "interview_invite")).to exist
  end

  describe "recorded run" do
    around do |example|
      VCR.use_cassette("documents/tags_misleading_filename", **Evals::Support::CASSETTE_OPTIONS) { example.run }
    end

    evaluates_step described_class, eval: true
  end
end

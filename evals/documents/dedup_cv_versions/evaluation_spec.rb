require "rails_helper"
require "net/http"
require_relative "evaluation"
require_relative "../../support/rspec"

RSpec.describe Evals::Documents::DedupCvVersions::Evaluation do
  extend Evals::Support::StepExamples

  describe ".metrics" do
    let(:similarities) { { "v1/v2" => 0.97, "other/v1" => 0.8, "other/v2" => 0.82 } }

    def metrics(flagged, unchanged: true)
      described_class.metrics(similarities:, flagged:, threshold: 0.95, unchanged:)
    end

    it "scores v1 and v2 flagged alone, with the margins on both sides of the threshold" do
      result = metrics([ %w[v1 v2] ])

      expect(result).to include(flagged_set_correct: 1, documents_unchanged: 1)
      expect(result[:margin_flagged]).to be_within(1e-9).of(0.02)
      expect(result[:margin_not_flagged]).to be_within(1e-9).of(0.13)
    end

    it "does not score a flagged (v1, other) pair as correct" do
      expect(metrics([ %w[v1 v2], %w[v1 other] ])).to include(flagged_set_correct: 0)
    end

    it "does not score a missed (v1, v2) pair as correct, whatever the order of the pair" do
      expect(metrics([])).to include(flagged_set_correct: 0)
      expect(metrics([ %w[v2 v1] ])).to include(flagged_set_correct: 1)
    end

    it "reports a changed document" do
      expect(metrics([ %w[v1 v2] ], unchanged: false)).to include(documents_unchanged: 0)
    end
  end

  # Live: embeddings come from the local Ollama and there is no cassette. Skipped when it is unreachable.
  describe "local run" do
    let(:ollama_base) { ENV.fetch("OLLAMA_API_BASE", "http://localhost:11434/v1") }

    def model_pulled?
      ids = JSON.parse(Net::HTTP.get(URI("#{ollama_base.delete_suffix('/')}/models"))).fetch("data").pluck("id")
      ids.intersect?([ LlmModels.embedding, "#{LlmModels.embedding}:latest" ])
    rescue StandardError
      false
    end

    before do
      skip "Ollama is not local (#{ollama_base})" unless %w[localhost 127.0.0.1 [::1]].include?(URI(ollama_base).host)
      skip "Ollama unreachable / model not pulled (ollama pull #{LlmModels.embedding})" unless model_pulled?
    end

    # The test config points Ollama at an unroutable host (spec/support/ruby_llm.rb); localhost is ignored by VCR and allowed by WebMock.
    around do |example|
      configured = RubyLLM.config.ollama_api_base
      RubyLLM.config.ollama_api_base = ollama_base
      example.run
    ensure
      RubyLLM.config.ollama_api_base = configured
    end

    evaluates_step described_class, eval: true, prosopite: false
  end
end

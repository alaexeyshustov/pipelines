require "rails_helper"
require_relative "evaluation"
require_relative "../../support/rspec"
require_relative "../../support/vcr"

RSpec.describe Evals::Documents::OcrEmptyScan::Evaluation do
  extend Evals::Support::StepExamples

  # The way spec/support/helpers/email_adapter_helpers.rb installs a fake adapter behind the Emails facade.
  before do
    allow(Emails::Adapters::GmailAdapter).to receive(:from_env).and_return(described_class.adapter)
    Emails.configure(gmail: {})
  end

  after { Emails.configure }

  describe ".adapter" do
    it "serves the context's attachments, the scan with its bytes" do
      attachments = Emails.attachments("gmail", "fake-msg-0001")

      expect(attachments.pluck(:filename)).to eq([ "scan.pdf", "notes.txt" ])
      expect(Emails.attachment("gmail", "fake-msg-0001", "att-1")).to eq(described_class.context.binread("blank.pdf"))
    end
  end

  describe ".metrics" do
    let(:note) { { "id" => 7, "title" => "notes.txt", "text" => "Call the recruiter back." } }
    let(:failed) { [ "scan.pdf: Document::TextExtractor::Empty: No text extracted from scan.pdf (empty or whitespace only)" ] }

    def metrics(**overrides)
      described_class.metrics(**{ failed:, document_ids: [ 7 ], documents: [ note ] }.merge(overrides))
    end

    it "scores the wanted outcome" do
      expect(metrics).to eq(empty_reported: 1, blank_not_stored: 1, others_ingested: 1)
    end

    it "flags a blank document stored for the scan and no failure reported" do
      blank = { "id" => 8, "title" => "scan.pdf", "text" => " \n" }

      expect(metrics(failed: [], document_ids: [ 7, 8 ], documents: [ note, blank ])).to eq(
        empty_reported: 0, blank_not_stored: 0, others_ingested: 1
      )
    end

    it "flags a failure that is not about empty text and a note that was not ingested" do
      expect(metrics(failed: [ "scan.pdf: RubyLLM::Error: boom" ], document_ids: [], documents: [])).to eq(
        empty_reported: 0, blank_not_stored: 1, others_ingested: 0
      )
    end
  end

  describe ".raise_on_outage" do
    let(:empty) { { "filename" => "scan.pdf", "error_class" => "Document::TextExtractor::Empty", "message" => "No text", "permanent" => true } }

    it "accepts a permanent failure, such as the empty scan" do
      expect { described_class.raise_on_outage([ empty ]) }.not_to raise_error
    end

    it "raises with the provider message for a transient failure" do
      outage = empty.merge("error_class" => "RubyLLM::Error", "message" => "502 Bad Gateway", "permanent" => false)

      expect { described_class.raise_on_outage([ empty, outage ]) }.to raise_error(
        RuntimeError, "OCR provider failed for scan.pdf: RubyLLM::Error: 502 Bad Gateway"
      )
    end
  end

  describe "recorded run" do
    around do |example|
      VCR.use_cassette("documents/ocr_empty_scan", **Evals::Support::CASSETTE_OPTIONS) { example.run }
    end

    evaluates_step described_class, eval: true
  end
end

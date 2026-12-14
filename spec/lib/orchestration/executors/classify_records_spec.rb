require "rails_helper"

RSpec.describe Orchestration::Executors::ClassifyRecords do
  let(:host) do
    stub_const("ClassifyRecordsHost", Class.new { include Orchestration::Executors::ClassifyRecords })
    ClassifyRecordsHost.new
  end
  let(:outcomes) { {} }

  before do
    allow(Orchestration::Heartbeat).to receive(:beat)
    allow(Tags::Classify).to receive(:call) { |item, **| outcomes.fetch(item.id) }
  end

  def classified(status, error: nil) = Tags::Classify::Result.new(status:, error:)

  it "reuses the per-record loop and its schemas" do
    expect(described_class.ancestors).to include(Orchestration::Executors::PerRecord)
  end

  describe "CLASSIFY_OUTPUT" do
    it "declares tagged and untagged id lists and a failed list" do
      expect(described_class::CLASSIFY_OUTPUT).to eq(
        tagged: Orchestration::Executors::PerRecord::ID_LIST,
        untagged: Orchestration::Executors::PerRecord::ID_LIST,
        failed: Orchestration::Executors::PerRecord::FAILED_LIST
      )
      expect(described_class::CLASSIFY_OUTPUT).to be_frozen
    end
  end

  describe "#classify" do
    it "buckets the outcomes into tagged, untagged and failed" do
      tagged = create(:email, classification_status: "pending")
      untagged = create(:email, classification_status: "failed")
      broken = create(:email, classification_status: "pending")
      outcomes.merge!(tagged.id => classified("tagged"), untagged.id => classified("untagged"),
                      broken.id => classified("failed", error: RubyLLM::Error.new("overloaded")))

      expect(host.send(:classify, EmailRepository, [ tagged.id, untagged.id, broken.id ])).to eq(
        "tagged" => [ tagged.id ], "untagged" => [ untagged.id ],
        "failed" => [ { "id" => broken.id, "error" => "RubyLLM::Error: overloaded" } ]
      )
    end

    it "classifies the records themselves with Tags::Classify" do
      email = create(:email, classification_status: "pending")
      outcomes[email.id] = classified("tagged")

      host.send(:classify, EmailRepository, [ email.id ])

      expect(Tags::Classify).to have_received(:call).with(email)
    end

    it "keeps the order of the ids within a bucket" do
      emails = create_list(:email, 3, classification_status: "pending")
      emails.each { |email| outcomes[email.id] = classified("tagged") }
      ids = emails.map(&:id).reverse

      expect(host.send(:classify, EmailRepository, ids)["tagged"]).to eq(ids)
    end

    it "skips a skipped result: it lands in no bucket" do
      email = create(:email, classification_status: "pending")
      outcomes[email.id] = classified("skipped")

      expect(host.send(:classify, EmailRepository, [ email.id ])).to eq("tagged" => [], "untagged" => [], "failed" => [])
    end

    it "only classifies pending and failed records" do
      %w[tagged untagged].each { |status| create(:email, classification_status: status) }
      ids = Email.pluck(:id)
      pending = create(:email, classification_status: "pending")
      failed = create(:email, classification_status: "failed")
      outcomes.merge!(pending.id => classified("tagged"), failed.id => classified("tagged"))

      output = host.send(:classify, EmailRepository, ids + [ pending.id, failed.id ])

      expect(output).to include("tagged" => contain_exactly(pending.id, failed.id), "failed" => [])
    end

    it "reports a failed result with the error's class and message" do
      email = create(:email, classification_status: "pending")
      outcomes[email.id] = classified("failed", error: Net::ReadTimeout.new("slow"))

      expect(host.send(:classify, EmailRepository, [ email.id ])["failed"]).to eq([ { "id" => email.id, "error" => "Net::ReadTimeout: Net::ReadTimeout with \"slow\"" } ])
    end

    it "does not add a failure entry for a result without an error" do
      email = create(:email, classification_status: "pending")
      outcomes[email.id] = classified("untagged")

      expect(host.send(:classify, EmailRepository, [ email.id ])).to include("failed" => [])
    end

    it "reports an exception from a record as failed with class and message, and goes on" do
      bad = create(:email, classification_status: "pending")
      good = create(:email, classification_status: "pending")
      allow(Tags::Classify).to receive(:call) do |item, **|
        item.id == bad.id ? raise(RubyLLM::ConnectionError, "reset") : classified("tagged")
      end

      output = host.send(:classify, EmailRepository, [ bad.id, good.id ])

      expect(output["tagged"]).to eq([ good.id ])
      expect(output["failed"]).to eq([ { "id" => bad.id, "error" => "RubyLLM::ConnectionError: reset" } ])
    end

    it "works for documents too" do
      document = create(:document, classification_status: "pending")
      outcomes[document.id] = classified("tagged")

      expect(host.send(:classify, DocumentRepository, [ document.id ])["tagged"]).to eq([ document.id ])
    end
  end

  describe "#ids_with" do
    it "returns the ids having the status" do
      expect(host.send(:ids_with, { 1 => "tagged", 2 => "untagged", 3 => "tagged" }, "tagged")).to eq([ 1, 3 ])
    end

    it "is empty when no id has the status" do
      expect(host.send(:ids_with, { 1 => "tagged" }, "failed")).to eq([])
    end
  end
end

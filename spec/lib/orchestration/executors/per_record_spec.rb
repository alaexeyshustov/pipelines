require "rails_helper"

RSpec.describe Orchestration::Executors::PerRecord do
  let(:host) do
    stub_const("PerRecordHost", Class.new { include Orchestration::Executors::PerRecord })
    PerRecordHost.new
  end

  before { allow(Orchestration::Heartbeat).to receive(:beat) }

  describe "ID_LIST" do
    it "is a frozen JSON schema for an array of integers" do
      expect(described_class::ID_LIST).to eq("type" => "array", "items" => { "type" => "integer" })
      expect(described_class::ID_LIST).to be_frozen
    end
  end

  describe "FAILED_LIST" do
    it "is a frozen JSON schema for an array of { id, error } objects" do
      expect(described_class::FAILED_LIST).to eq(
        "type" => "array",
        "items" => {
          "type" => "object",
          "properties" => { "id" => { "type" => "integer" }, "error" => { "type" => "string" } }
        }
      )
      expect(described_class::FAILED_LIST).to be_frozen
    end
  end

  describe "#each_record" do
    let(:failed) { [] }

    def visit(scope, ids)
      visited = []
      host.send(:each_record, scope, ids, failed) { |record| visited << record }
      visited
    end

    it "yields the records of the scope whose id is listed, in the order of the ids" do
      first, second, third = create_list(:email, 3)

      expect(visit(Email.all, [ third.id, first.id ])).to eq([ third, first ])
      expect(second).to be_persisted
    end

    it "yields a repeated id once" do
      email = create(:email)

      expect(visit(Email.all, [ email.id, email.id ])).to eq([ email ])
    end

    it "ignores ids without a record" do
      email = create(:email)

      expect(visit(Email.all, [ 0, email.id, email.id + 1000 ])).to eq([ email ])
    end

    it "ignores records outside the scope" do
      pending_email = create(:email, classification_status: "pending")
      tagged_email = create(:email, classification_status: "tagged")

      expect(visit(Email.where(classification_status: "pending"), [ pending_email.id, tagged_email.id ])).to eq([ pending_email ])
    end

    it "yields nothing for no ids" do
      create(:email)

      expect(visit(Email.all, [])).to eq([])
    end

    it "returns nothing worth keeping and leaves failed empty when nothing raises" do
      email = create(:email)

      visit(Email.all, [ email.id ])

      expect(failed).to be_empty
    end

    it "beats the heartbeat before each record is handled" do
      records = create_list(:email, 2)
      order = []
      allow(Orchestration::Heartbeat).to receive(:beat) { order << :beat }

      host.send(:each_record, Email.all, records.map(&:id), failed) { |_record| order << :record }

      expect(order).to eq(%i[beat record beat record])
    end

    it "does not beat when there is no record to handle" do
      visit(Email.all, [ 0 ])

      expect(Orchestration::Heartbeat).not_to have_received(:beat)
    end

    it "records an exception as { id, error } with class and message, and goes on" do
      bad, good = create_list(:email, 2)
      handled = []

      host.send(:each_record, Email.all, [ bad.id, good.id ], failed) do |record|
        raise ArgumentError, "boom" if record == bad

        handled << record
      end

      expect(failed).to eq([ { "id" => bad.id, "error" => "ArgumentError: boom" } ])
      expect(handled).to eq([ good ])
    end

    it "does not rescue exceptions outside StandardError" do
      email = create(:email)

      expect { host.send(:each_record, Email.all, [ email.id ], failed) { raise NotImplementedError, "nope" } }
        .to raise_error(NotImplementedError)
    end

    it "appends to the given failed list" do
      email = create(:email)
      failed << { "id" => 1, "error" => "earlier" }

      host.send(:each_record, Email.all, [ email.id ], failed) { raise "again" }

      expect(failed.pluck("error")).to eq([ "earlier", "RuntimeError: again" ])
    end
  end

  describe "#failure" do
    it "builds the { id, error } hash" do
      expect(host.send(:failure, 7, "bad")).to eq("id" => 7, "error" => "bad")
    end
  end

  it "keeps its helpers private" do
    expect(host).not_to respond_to(:each_record)
    expect(host).not_to respond_to(:failure)
  end
end

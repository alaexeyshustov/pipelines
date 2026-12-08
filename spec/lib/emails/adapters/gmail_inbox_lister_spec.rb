require "rails_helper"

RSpec.describe Emails::Adapters::GmailInboxLister do
  subject(:lister) { described_class.new(service) }

  let(:service) { Google::Apis::GmailV1::GmailService.new }
  let(:json) { { "Content-Type" => "application/json" } }
  let(:base_url) { GmailHelpers::GMAIL_BASE_URL }

  def query_of(request) = Rack::Utils.parse_query(request.uri.query)

  def stub_history(query = {}, status: 200, body: {})
    stub_request(:get, "#{base_url}/history").with(query: hash_including(query))
      .to_return(status: status, headers: json, body: body.to_json)
  end

  def stub_messages(query = {}, body: {})
    stub_request(:get, "#{base_url}/messages").with(query: hash_including(query))
      .to_return(status: 200, headers: json, body: body.to_json)
  end

  def added(*ids) = { id: "1", messagesAdded: ids.map { |id| { message: { id: id } } } }

  def labelled(id, *labels) = { id: "2", labelsAdded: [ { message: { id: id }, labelIds: labels } ] }

  it "fetches pages of 500" do
    expect(described_class::PAGE_SIZE).to eq(500)
  end

  describe "#since" do
    it "asks for INBOX history from the given id" do
      stub_history
      lister.since("100")

      expect(a_request(:get, %r{/history\?}).with { |request|
        query_of(request).values_at("startHistoryId", "labelId") == %w[100 INBOX]
      }).to have_been_made.once
    end

    it "asks for messageAdded and labelAdded history" do
      # Checked on the service call: the Google client sends only one of two repeated query keys.
      allow(service).to receive(:list_user_histories).and_return(Google::Apis::GmailV1::ListHistoryResponse.new)

      lister.since("100")

      expect(service).to have_received(:list_user_histories)
        .with("me", start_history_id: "100", history_types: %w[messageAdded labelAdded], label_id: "INBOX", page_token: nil)
    end

    it "sends no page token on the first request" do
      stub_history
      lister.since("100")

      expect(a_request(:get, %r{/history\?}).with { |request| !query_of(request).key?("pageToken") }).to have_been_made.once
    end

    it "pages through history, following the page token, without repeats" do
      stub_history({ "startHistoryId" => "100" }, body: { history: [ added("a", "b") ], nextPageToken: "p2" })
      stub_history({ "pageToken" => "p2" }, body: { history: [ added("b", "c") ] })

      expect(lister.since("100")).to eq(%w[a b c])
    end

    it "keeps the same history id on later pages" do
      stub_history({ "startHistoryId" => "100" }, body: { history: [ added("a") ], nextPageToken: "p2" })
      stub_history({ "startHistoryId" => "100", "pageToken" => "p2" }, body: { history: [ added("b") ] })

      expect(lister.since("100")).to eq(%w[a b])
    end

    it "stops after a page without a next token" do
      stub = stub_history(body: { history: [ added("a") ] })

      lister.since("100")

      expect(stub).to have_been_requested.once
    end

    it "returns a message that was given the INBOX label" do
      stub_history(body: { history: [ labelled("m", "INBOX") ] })

      expect(lister.since("100")).to eq(%w[m])
    end

    it "returns a message among several labels when one is INBOX" do
      stub_history(body: { history: [ labelled("m", "STARRED", "INBOX") ] })

      expect(lister.since("100")).to eq(%w[m])
    end

    it "ignores messages given any other label" do
      stub_history(body: { history: [ labelled("m", "STARRED") ] })

      expect(lister.since("100")).to eq([])
    end

    it "ignores a label entry without label ids" do
      stub_history(body: { history: [ { id: "2", labelsAdded: [ { message: { id: "m" } } ] } ] })

      expect(lister.since("100")).to eq([])
    end

    it "returns an id once when it was both added and labelled" do
      stub_history(body: { history: [ { id: "2", messagesAdded: [ { message: { id: "m" } } ],
                                        labelsAdded: [ { message: { id: "m" }, labelIds: %w[INBOX] } ] } ] })

      expect(lister.since("100")).to eq(%w[m])
    end

    it "lists added messages before labelled ones, record by record" do
      stub_history(body: { history: [ { id: "1", messagesAdded: [ { message: { id: "a" } } ],
                                        labelsAdded: [ { message: { id: "b" }, labelIds: %w[INBOX] } ] },
                                      { id: "2", messagesAdded: [ { message: { id: "c" } } ] } ] })

      expect(lister.since("100")).to eq(%w[a b c])
    end

    it "skips entries without a message" do
      stub_history(body: { history: [ { id: "1", messagesAdded: [ {} ], labelsAdded: [ { labelIds: %w[INBOX] } ] } ] })

      expect(lister.since("100")).to eq([])
    end

    it "returns no ids for a history record with neither additions nor labels" do
      stub_history(body: { history: [ { id: "1" } ] })

      expect(lister.since("100")).to eq([])
    end

    it "returns no ids when nothing changed" do
      stub_history(body: { historyId: "101" })

      expect(lister.since("100")).to eq([])
    end

    it "returns no ids when the response is empty" do
      allow(service).to receive(:list_user_histories).and_return(nil)

      expect(lister.since("100")).to eq([])
    end

    it "raises HistoryExpiredError naming the history when Gmail no longer has it (404)" do
      stub_history(status: 404, body: { error: { code: 404, message: "Not Found" } })

      expect { lister.since("1") }.to raise_error(Emails::HistoryExpiredError, "Gmail history 1 is gone")
    end

    it "re-raises other client errors" do
      stub_history(status: 400, body: { error: { code: 400, message: "Bad" } })

      expect { lister.since("1") }.to raise_error(Google::Apis::ClientError)
    end
  end

  describe "#after" do
    let(:from) { Time.utc(2026, 1, 5, 3, 30) }

    it "lists INBOX messages of the user from the epoch second, 500 per page" do
      stub_messages
      lister.after(from)

      expect(a_request(:get, %r{/messages\?}).with { |request|
        query_of(request).except("labelIds") == { "maxResults" => "500", "q" => "after:#{from.to_i}" } &&
          request.uri.query.include?("labelIds=INBOX")
      }).to have_been_made.once
    end

    it "restricts the listing to the INBOX label as a list" do
      allow(service).to receive(:list_user_messages).and_return(Google::Apis::GmailV1::ListMessagesResponse.new)

      lister.after(from)

      expect(service).to have_received(:list_user_messages)
        .with("me", max_results: 500, q: "after:#{from.to_i}", label_ids: [ "INBOX" ], page_token: nil)
    end

    it "follows page tokens and returns ids without repeats" do
      stub_messages({ "q" => "after:#{from.to_i}" }, body: { messages: [ { id: "a" }, { id: "b" } ], nextPageToken: "p2" })
      stub_messages({ "pageToken" => "p2" }, body: { messages: [ { id: "b" }, { id: "c" } ] })

      expect(lister.after(from)).to eq(%w[a b c])
    end

    it "adds an epoch upper bound when before is given" do
      before_time = Time.utc(2026, 1, 11)
      stub = stub_messages({ "q" => "after:#{from.to_i} before:#{before_time.to_i}" }, body: { messages: [ { id: "a" } ] })

      expect(lister.after(from, before: before_time)).to eq(%w[a])
      expect(stub).to have_been_requested
    end

    it "sends no upper bound by default" do
      stub_messages
      lister.after(from)

      expect(a_request(:get, %r{/messages\?}).with { |request| query_of(request)["q"] == "after:#{from.to_i}" }).to have_been_made
    end

    it "never sends a YYYY/MM/DD date, which Gmail reads as Pacific time" do
      stub_messages
      lister.after(from, before: Time.utc(2026, 1, 11))

      expect(a_request(:get, %r{/messages\?}).with { |request| query_of(request)["q"] !~ %r{\d{4}/\d{2}/\d{2}} }).to have_been_made
    end

    it "accepts a TimeWithZone as well as a Time" do
      stub_messages
      lister.after(Time.utc(2026, 1, 5).to_date.in_time_zone("UTC"))

      expect(a_request(:get, %r{/messages\?}).with { |request| query_of(request)["q"] == "after:#{Time.utc(2026, 1, 5).to_i}" }).to have_been_made
    end

    it "returns no ids when the listing has no messages" do
      stub_messages(body: {})

      expect(lister.after(from)).to eq([])
    end

    it "returns no ids when the response is empty" do
      allow(service).to receive(:list_user_messages).and_return(nil)

      expect(lister.after(from)).to eq([])
    end

    it "skips messages without an id" do
      stub_messages(body: { messages: [ { id: "a" }, { threadId: "t" } ] })

      expect(lister.after(from)).to eq(%w[a])
    end

    it "sends no page token on the first request" do
      stub_messages
      lister.after(from)

      expect(a_request(:get, %r{/messages\?}).with { |request| !query_of(request).key?("pageToken") }).to have_been_made.once
    end
  end
end

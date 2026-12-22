require "rails_helper"

# GH #269: google-apis-core sends Gmail requests through Faraday, so they get client spans; the search text in
# `q=` (it can hold a user's mailbox query) must stay out of them.
RSpec.describe "OpenTelemetry spans for Gmail calls" do # rubocop:disable RSpec/DescribeClass
  include GmailHelpers

  subject(:adapter) { Emails::Adapters::GmailAdapter.from_env }

  let(:messages_url) { "#{GmailHelpers::GMAIL_BASE_URL}/messages" }

  before do
    setup_gmail
    stub_request(:get, messages_url).with(query: hash_including("q" => "from:secret-recruiter@example.com"))
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { messages: [] }.to_json)
  end

  after { teardown_gmail }

  it "records an HTTP client span for a search without the query string or its q= value", :aggregate_failures do
    adapter.search_messages("from:secret-recruiter@example.com", max_results: 1)

    http = otel_spans.select { |span| span.kind == :client && span.attributes.to_h.keys.any? { |key| key.start_with?("http.", "url.") } }
    expect(a_request(:get, messages_url).with(query: hash_including("q" => "from:secret-recruiter@example.com")))
      .to have_been_made.once
    expect(http).not_to be_empty
    http.each do |span|
      attributes = span.attributes.to_h
      expect(attributes.slice("url.full", "http.url").values).to all(satisfy { |url| !url.include?("?") && !url.include?("q=") })
    end
    expect(otel_spans.map { |span| otel_span_text(span) }.join).not_to include("secret-recruiter")
  end
end

require "rails_helper"

RSpec.describe Telemetry::SpanRedaction do
  let(:tracer) { otel_tracer }

  def only_span
    otel_spans.sole
  end

  describe ".scrub_value" do
    it "replaces url.query with [FILTERED], whatever the value" do
      expect(described_class.scrub_value("url.query", "code=secret")).to eq("[FILTERED]")
    end

    it "replaces a nil url.query too" do
      expect(described_class.scrub_value("url.query", nil)).to eq("[FILTERED]")
    end

    %w[http.target http.url url.full].each do |key|
      it "drops the query from #{key}" do
        expect(described_class.scrub_value(key, "https://example.com/a/b?code=secret&x=1")).to eq("https://example.com/a/b")
      end

      it "leaves a #{key} without a query unchanged" do
        expect(described_class.scrub_value(key, "https://example.com/a/b")).to eq("https://example.com/a/b")
      end
    end

    it "returns an empty string for a target that is only a query" do
      expect(described_class.scrub_value("http.target", "?code=secret")).to eq("")
    end

    it "cuts at the first question mark when the query holds another one" do
      expect(described_class.scrub_value("http.url", "https://e.com/p?a=b?c")).to eq("https://e.com/p")
    end

    it "returns an empty string for an empty URL" do
      expect(described_class.scrub_value("url.full", "")).to eq("")
    end

    it "leaves a non-string URL value alone" do
      expect(described_class.scrub_value("url.full", 42)).to eq(42)
    end

    it "leaves other keys alone, even when they look like URLs with a query" do
      expect(described_class.scrub_value("custom", "https://e.com/p?a=b")).to eq("https://e.com/p?a=b")
    end
  end

  describe ".scrub" do
    it "scrubs every pair and keeps the keys" do
      result = described_class.scrub("url.query" => "q=1", "http.url" => "https://e.com/p?q=1", "kept" => "yes")

      expect(result).to eq("url.query" => "[FILTERED]", "http.url" => "https://e.com/p", "kept" => "yes")
    end
  end

  describe "on a span" do
    it "scrubs attributes given at creation" do
      tracer.start_span("s", attributes: { "url.full" => "https://e.com/p?code=secret", "url.query" => "code=secret" }).finish

      expect(only_span.attributes).to eq("url.full" => "https://e.com/p", "url.query" => "[FILTERED]")
    end

    it "accepts creation without attributes" do
      tracer.start_span("s").finish

      expect(only_span.attributes).to eq({}) # an empty hash, not nil
    end

    it "passes other creation options through" do
      tracer.start_span("s", kind: :client).finish

      expect(only_span.kind).to eq(:client)
    end

    it "scrubs attributes written with []=" do
      tracer.in_span("s") { |span| span["http.target"] = "/p?code=secret" }

      expect(only_span.attributes).to eq("http.target" => "/p")
    end

    it "scrubs url.query written with set_attribute", :aggregate_failures do
      tracer.in_span("s") { |span| span.set_attribute("url.query", "code=secret") }

      expect(only_span.attributes).to eq("url.query" => "[FILTERED]")
      expect(otel_span_text(only_span)).not_to include("secret")
    end

    it "scrubs url.full written with set_attribute", :aggregate_failures do
      tracer.in_span("s") { |span| span.set_attribute("url.full", "https://x/cb?code=secret") }

      expect(only_span.attributes).to eq("url.full" => "https://x/cb")
      expect(otel_span_text(only_span)).not_to include("secret")
    end

    it "scrubs attributes written with add_attributes" do
      tracer.in_span("s") { |span| span.add_attributes("url.query" => "code=secret", "plain" => "v") }

      expect(only_span.attributes).to eq("url.query" => "[FILTERED]", "plain" => "v")
    end

    it "keeps the class and the stack frames of a recorded exception, never its message", :aggregate_failures do
      error = ActiveRecord::StatementInvalid.new("SELECT 'secret'")
      error.set_backtrace([ "app/x.rb:1:in 'a'", "app/y.rb:2:in 'b'" ])
      tracer.in_span("s") { |span| span.record_exception(error) }

      event = only_span.events.sole
      expect(event.name).to eq("exception")
      expect(event.attributes).to eq("exception.type" => "ActiveRecord::StatementInvalid",
                                     "exception.stacktrace" => "app/x.rb:1:in 'a'\napp/y.rb:2:in 'b'")
      expect(otel_span_text(only_span)).not_to include("secret")
    end

    it "records no stacktrace for an exception that was never raised" do
      tracer.in_span("s") { |span| span.record_exception(RuntimeError.new("secret")) }

      expect(only_span.events.sole.attributes).to eq("exception.type" => "RuntimeError")
    end

    it "merges caller-given attributes into the exception event" do
      tracer.in_span("s") { |span| span.record_exception(RuntimeError.new("boom"), attributes: { "exception.escaped" => true }) }

      expect(only_span.events.sole.attributes).to eq("exception.type" => "RuntimeError", "exception.escaped" => true)
    end

    it "treats nil caller attributes as none" do
      tracer.in_span("s") { |span| span.record_exception(RuntimeError.new("boom"), attributes: nil) }

      expect(only_span.events.sole.attributes.keys).to eq([ "exception.type" ])
    end

    it "does not touch events that are not exceptions" do
      tracer.in_span("s") { |span| span.add_event("note", attributes: { "k" => "https://e.com/p?q=1" }) }

      event = only_span.events.sole
      expect([ event.name, event.attributes ]).to eq([ "note", { "k" => "https://e.com/p?q=1" } ])
    end

    it "records an exception raised through in_span with its frames but without its message", :aggregate_failures do
      expect { tracer.in_span("s") { raise "secret message" } }.to raise_error("secret message")

      attributes = only_span.events.sole.attributes
      expect(attributes["exception.type"]).to eq("RuntimeError")
      expect(attributes["exception.stacktrace"]).to include("span_redaction_spec.rb")
      expect(otel_span_text(only_span)).not_to include("secret")
    end
  end
end

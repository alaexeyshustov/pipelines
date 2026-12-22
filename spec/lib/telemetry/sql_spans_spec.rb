require "rails_helper"

RSpec.describe Telemetry::SqlSpans, prosopite: false do
  include ActiveSupport::Testing::TimeHelpers

  let(:tracer) { otel_tracer }
  let(:connection) { ActiveRecord::Base.connection }

  def sql_spans
    otel_spans_named("sql")
  end

  def notify(payload = {}, duration_ms: 20)
    start = Time.current
    event = ActiveSupport::Notifications::Event.new(described_class::EVENT, start, start + (duration_ms / 1000.0), "id", payload)
    described_class.record(tracer, event)
  end

  describe "the live subscriber" do
    it "makes a client span per query inside a trace", :aggregate_failures do
      parent = tracer.in_span("parent") do |span|
        Orchestration::Pipeline.where(name: "needle").to_a
        span
      end

      span = sql_spans.find { |candidate| candidate.attributes["db.query.summary"] == "Orchestration::Pipeline Load" }
      expect(span.kind).to eq(:client)
      expect(span.parent_span_id).to eq(parent.context.span_id)
      expect(span.trace_id).to eq(parent.context.trace_id)
      expect(span.attributes).to include("db.system.name" => "sqlite", "db.operation.name" => "SELECT")
    end

    it "makes no span outside a trace" do
      Orchestration::Pipeline.where(name: "needle").to_a

      expect(sql_spans).to be_empty
    end

    it "never records the statement text or literals" do
      tracer.in_span("parent") do
        Orchestration::Pipeline.where(name: "needle@example.com").to_a
        connection.select_value("SELECT 'literal-secret'")
      end

      expect(sql_spans).not_to be_empty
      expect(sql_spans.map { |span| otel_span_text(span) }.join).not_to match(/needle|literal-secret|FROM/)
    end

    it "marks a failing query's span as an error without the message", :aggregate_failures do
      tracer.in_span("parent") { expect { connection.execute("SELECT * FROM no_such_table_secret") }.to raise_error(ActiveRecord::StatementInvalid) }

      span = sql_spans.sole
      expect(span.status.code).to eq(OpenTelemetry::Trace::Status::ERROR)
      expect(span.status.description).to eq("Unhandled exception of type: ActiveRecord::StatementInvalid")
      expect(otel_span_text(span)).not_to include("no_such_table_secret")
    end
  end

  describe ".record" do
    it "uses the upcased first word of the statement as the operation" do
      tracer.in_span("parent") { notify({ sql: "  insert into t values (1)", name: "T Create" }) }

      expect(sql_spans.sole.attributes).to eq(
        "db.system.name" => "sqlite", "db.operation.name" => "INSERT", "db.query.summary" => "T Create"
      )
    end

    it "omits the summary when Rails gave the query no name" do
      tracer.in_span("parent") { notify({ sql: "SELECT 1", name: nil }) }

      expect(sql_spans.sole.attributes.keys).to contain_exactly("db.system.name", "db.operation.name")
    end

    it "records an empty-string name as a summary" do
      tracer.in_span("parent") { notify({ sql: "SELECT 1", name: "" }) }

      expect(sql_spans.sole.attributes).to include("db.query.summary" => "")
    end

    it "keeps SCHEMA and cached query names as the summary" do
      tracer.in_span("parent") { notify({ sql: "PRAGMA table_info(t)", name: "SCHEMA", cached: true }) }

      expect(sql_spans.sole.attributes).to include("db.operation.name" => "PRAGMA", "db.query.summary" => "SCHEMA")
    end

    it "omits the operation when there is no statement" do
      tracer.in_span("parent") { notify({ name: "Nameless" }) }

      expect(sql_spans.sole.attributes.keys).to contain_exactly("db.system.name", "db.query.summary")
    end

    it "omits the operation when the statement does not start with a word" do
      tracer.in_span("parent") { notify({ sql: "(SELECT 1)", name: nil }) }

      expect(sql_spans.sole.attributes.keys).to eq([ "db.system.name" ])
    end

    it "leaves the status unset when the query did not fail" do
      tracer.in_span("parent") { notify({ sql: "SELECT 1" }) }

      expect(sql_spans.sole.status.code).to eq(OpenTelemetry::Trace::Status::UNSET)
    end

    it "marks the span as an error with the exception class only", :aggregate_failures do
      tracer.in_span("parent") { notify({ sql: "SELECT 1", exception_object: ArgumentError.new("secret") }) }

      status = sql_spans.sole.status
      expect(status.code).to eq(OpenTelemetry::Trace::Status::ERROR)
      expect(status.description).to eq("Unhandled exception of type: ArgumentError")
    end

    it "stamps the span with the exact UTC instant, start being the duration earlier", :aggregate_failures do
      frozen = Time.utc(2026, 1, 2, 3, 4, 5)
      travel_to(frozen) { tracer.in_span("parent") { notify({ sql: "SELECT 1" }, duration_ms: 250) } }

      span = sql_spans.sole
      expect(span.end_timestamp).to eq(frozen.to_i * 1_000_000_000)
      expect(span.start_timestamp).to be_within(1_000).of((frozen.to_i * 1_000_000_000) - 250_000_000)
    end

    it "spans the event's duration, ending now" do
      tracer.in_span("parent") { notify({ sql: "SELECT 1" }, duration_ms: 500) }

      span = sql_spans.sole
      nanos = span.end_timestamp - span.start_timestamp
      expect(nanos).to be_within(1_000_000).of(500_000_000)
      expect(span.end_timestamp / 1e9).to be_within(5).of(Time.current.to_f)
    end
  end
end

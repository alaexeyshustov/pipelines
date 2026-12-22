module Telemetry
  # One client span per SQL statement, made from `sql.active_record` (U1/U5). Only the operation and Rails' query
  # name are recorded, never the statement: SQLite runs through prepared statements, which the sqlite3 gem
  # instrumentation misses, and `select_value("... 'literal'")` carries literals even without binds.
  # Queries outside a trace (boot, console, factories) get no span.
  module SqlSpans
    EVENT = "sql.active_record".freeze

    # The five-argument block form hands over Time objects and builds no Event (CPU, allocation and GC sampling).
    def self.subscribe(tracer)
      ActiveSupport::Notifications.subscribe(EVENT) do |_name, start, finish, _id, payload|
        record_span(tracer, payload, start, finish) if OpenTelemetry::Trace.current_span.context.valid?
      end
    end

    def self.record(tracer, event)
      finished = Time.now.utc
      record_span(tracer, event.payload, Time.at(finished.to_f - (event.duration / 1000.0), in: "UTC"), finished)
    end

    def self.record_span(tracer, payload, start, finish)
      span = tracer.start_span("sql", kind: :client, attributes: attributes(payload), start_timestamp: start.utc)
      error = payload[:exception_object]
      span.status = OpenTelemetry::Trace::Status.error("Unhandled exception of type: #{error.class}") if error
      span.finish(end_timestamp: finish.utc)
    end

    def self.attributes(payload)
      attributes = { "db.system.name" => "sqlite" }
      operation = payload[:sql].to_s[/\A\s*(\w+)/, 1]
      attributes["db.operation.name"] = operation.upcase if operation
      attributes["db.query.summary"] = payload[:name].to_s if payload[:name]
      attributes
    end
  end
end

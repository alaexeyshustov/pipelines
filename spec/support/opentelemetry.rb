# In-memory span capture for telemetry specs (GH #269). Nothing is exported: the processor below is the only one
# this file adds, and the test env exports through none (config/initializers/opentelemetry.rb, step 3).
ENV["OTEL_TRACES_EXPORTER"] = "none" # U9: no exporter from the environment, whatever OTEL_EXPORTER_OTLP_ENDPOINT says.

require "opentelemetry/sdk"

module OpenTelemetrySupport
  EXPORTER = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new

  # Test-env wiring: the initializer configures the SDK; this adds the in-memory exporter.
  def self.install!
    OpenTelemetry.tracer_provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(EXPORTER))
  end

  module Helpers
    def otel_exporter
      EXPORTER
    end

    def otel_tracer
      OpenTelemetry.tracer_provider.tracer("pipelines-spec")
    end

    def otel_spans
      otel_exporter.finished_spans
    end

    def otel_span_named(name)
      otel_spans.find { |span| span.name == name }
    end

    def otel_spans_named(name)
      otel_spans.select { |span| span.name == name }
    end

    # Every parent of `span` among the finished spans, nearest first.
    def otel_ancestors(span)
      by_id = otel_spans.index_by(&:span_id)
      chain = []
      while (parent = by_id[span.parent_span_id])
        chain << parent
        span = parent
      end
      chain
    end

    # Every string anywhere in a span that could hold request or job data: name, attributes, status and events.
    def otel_span_text(span)
      events = span.events.to_a.flat_map { |event| [ event.name, *event.attributes.to_h.flatten ] }
      [ span.name, span.status&.description, *span.attributes.to_h.flatten, *events ].compact.map(&:to_s).join("\n")
    end
  end
end

OpenTelemetrySupport.install!

RSpec.configure do |config|
  config.include OpenTelemetrySupport::Helpers
  config.after { OpenTelemetrySupport::EXPORTER.reset }
end

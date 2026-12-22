# OpenTelemetry tracing (GH #269, docs/telemetry.md, ADR 0022).
#
# The SDK is configured in every environment so spans always exist; what changes is the exporter. Spans leave the
# process only outside the test env and only when OTEL_EXPORTER_OTLP_ENDPOINT is set.
require "opentelemetry/sdk"
require "opentelemetry/exporter/otlp"
require "opentelemetry/instrumentation/rack"
require "opentelemetry/instrumentation/action_pack"
require "opentelemetry/instrumentation/active_job"
require "opentelemetry/instrumentation/faraday"
# lib/ is not autoloadable while initializers run (Zeitwerk sets up later); Zeitwerk skips constants already defined.
%w[span_redaction sql_spans].each { |name| require_relative "../../lib/telemetry/#{name}" }

exporting = !Rails.env.test? && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"].present?
# The SDK reads this variable and defaults to "otlp". Pin it to "none" and add the exporter by hand below, so the
# test env never builds one (U9), whatever OTEL_TRACES_EXPORTER or OTEL_EXPORTER_OTLP_ENDPOINT say.
ENV["OTEL_TRACES_EXPORTER"] = "none"

OpenTelemetry.logger = Rails.logger # the SDK logs every instrumentation install to stderr otherwise

OpenTelemetry::SDK.configure do |config|
  config.service_name = ENV.fetch("OTEL_SERVICE_NAME", "pipelines")

  config.use "OpenTelemetry::Instrumentation::Rack", untraced_endpoints: [ "/up" ] # load-balancer health polling
  config.use "OpenTelemetry::Instrumentation::ActionPack"
  config.use "OpenTelemetry::Instrumentation::ActiveJob", span_naming: :job_class # no job arguments are recorded (U6)
  config.use "OpenTelemetry::Instrumentation::Faraday"

  if exporting
    config.add_span_processor(
      OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(OpenTelemetry::Exporter::OTLP::Exporter.new)
    )
  end
end

# The SDK registers no at_exit hook: without this the batch processor drops what it has not yet sent.
at_exit { OpenTelemetry.tracer_provider.shutdown } if exporting

# Exception messages and URL query strings never reach a span (U4, U7, U12).
OpenTelemetry::SDK::Trace::Span.prepend(Telemetry::SpanRedaction::Span)
OpenTelemetry::SDK::Trace::Tracer.prepend(Telemetry::SpanRedaction::Tracer)

# One span per SQL statement, operation only (U1/U5): the active_record instrumentation makes ORM spans but no SQL
# span, and the sqlite3 instrumentation misses Rails' prepared statements.
Telemetry::SqlSpans.subscribe(OpenTelemetry.tracer_provider.tracer("pipelines.sql"))

RubyLLM::OpenTelemetry.enable(content: false)

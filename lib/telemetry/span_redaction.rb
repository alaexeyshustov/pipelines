module Telemetry
  # Keeps request data out of spans (ADR 0022). Neither hook exists in the instrumentations' options:
  # - exceptions: `Span#record_exception` stores the message (and `full_message` repeats it in the stacktrace); ours can
  #   carry SQL literals (ActiveRecord::StatementInvalid) or email text; only the class and the frames are kept (U12).
  # - URLs: Rack records the raw query string in `url.query` and `http.target` (OAuth `code`, search terms), Faraday
  #   in `url.full` / `http.url` (U4, U7); `url.query` becomes `[FILTERED]` and the others lose their query.
  # Attributes are cleaned where they are written (a span processor runs under the span's lock and cannot write):
  # at creation, in `set_attribute` (and `[]=`) and in `add_attributes`.
  # - stack frames: kept as `exception.stacktrace` (frames hold paths and method names, not messages); an exception that
  #   was never raised has none.
  module SpanRedaction
    FILTERED = "[FILTERED]".freeze
    URL_KEYS = %w[http.target http.url url.full].freeze

    def self.scrub(attributes)
      attributes.to_h { |key, value| [ key, scrub_value(key, value) ] }
    end

    def self.scrub_value(key, value)
      if key == "url.query"
        FILTERED
      elsif URL_KEYS.include?(key) && value.is_a?(String)
        value.split("?", 2).first.to_s
      else
        value
      end
    end

    # Prepended to OpenTelemetry::SDK::Trace::Span.
    module Span
      def record_exception(exception, attributes: nil)
        details = { "exception.type" => exception.class.to_s }
        frames = exception.backtrace
        details["exception.stacktrace"] = frames.join("\n") if frames
        add_event("exception", attributes: details.merge(attributes || {}))
      end

      # archspec's naming rule bans defining `set_*`; this must override the SDK's writer, which the instrumentations call.
      # archspec:disable-next-line naming.forbidden -- overrides OpenTelemetry::SDK::Trace::Span#set_attribute to scrub URLs
      def set_attribute(key, value)
        super(key, SpanRedaction.scrub_value(key, value))
      end

      def []=(key, value)
        set_attribute(key, value)
      end

      def add_attributes(attributes)
        super(SpanRedaction.scrub(attributes))
      end
    end

    # Prepended to OpenTelemetry::SDK::Trace::Tracer: attributes given at creation never reach the span's own writers.
    module Tracer
      def start_span(name, attributes: nil, **options)
        super(name, attributes: (SpanRedaction.scrub(attributes) if attributes), **options)
      end
    end
  end
end

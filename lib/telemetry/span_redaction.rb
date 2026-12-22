module Telemetry
  # Keeps request data out of spans where instrumentation options offer no hook (ADR 0022):
  # - exceptions: messages can carry SQL literals or email text, so keep only the class and stack frames.
  # - URLs: Rack and Faraday record raw query strings (OAuth code, search terms).
  # Scrubbing happens at write time because span processors run under the span's lock and cannot mutate attributes.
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

    module Span
      def record_exception(exception, attributes: nil)
        details = { "exception.type" => exception.class.to_s }
        frames = exception.backtrace
        details["exception.stacktrace"] = frames.join("\n") if frames
        add_event("exception", attributes: details.merge(attributes || {}))
      end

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

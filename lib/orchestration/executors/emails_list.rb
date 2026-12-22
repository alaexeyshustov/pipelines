module Orchestration
  module Executors
    # Syncs providers serially so SQLite cursor writes stay serial (ADR 0023).
    class EmailsList
      include Orchestration::Executable

      DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/

      class ProviderFailure < StandardError; end

      input_schema(
        providers: {
          "type" => "array", "items" => { "type" => "string", "enum" => Emails::PROVIDER_NAMES }, "minItems" => 1,
          "description" => "Mailboxes to read."
        },
        date_from: { "description" => "Received on or after. Leave empty to fetch mail received since the last sync." },
        date_to: { "description" => "Received on or before. Leave empty for up to now." }
      )
      output_schema(
        email_ids: PerRecord::ID_LIST,
        providers: { "type" => "object", "description" => "Per provider: mode (the one attempted, when it failed), counts and, when it failed, the error." }
      )

      def self.call(providers:, date_from: nil, date_to: nil, **_kwargs)
        new(providers:, date_from:, date_to:).execute
      end

      def self.run_hints
        synced = EmailRepository.last_synced_at_by_provider
        list = Emails::PROVIDER_NAMES.map { |provider| "#{provider} #{synced[provider]&.in_time_zone&.strftime('%Y-%m-%d %H:%M') || 'never'}" }
        { "providers" => "Last synced: #{list.join(', ')}" }
      end

      def initialize(providers:, date_from: nil, date_to: nil, **_kwargs)
        @providers = providers
        @date_from = date_from
        @date_to = date_to
      end

      def execute
        providers, date_from, date_to = validated_input
        new_ids = Array.new # : Array[Integer]
        report = providers.index_with { |provider| list(provider, date_from, date_to, new_ids) }
        output = { "email_ids" => (new_ids + backlog_ids(providers)).uniq, "providers" => report }
        raise ProviderFailure, failure_message(report, output) if report.values.none? { |entry| worked?(entry) }

        output
      end

      private

      def list(provider, date_from, date_to, new_ids)
        Orchestration::Heartbeat.beat
        result = Email::InboxSync.call(provider:, date_from:, date_to:)
        error = result.error
        return { "mode" => "skipped" } if error.is_a?(Emails::NotConfigured)
        return failed_entry(result.mode || "unknown", "#{error.class}: #{error.message}") if error

        new_ids.concat(result.email_ids.to_a)
        result.counts.to_h.merge("mode" => result.mode.to_s)
      end

      def failed_entry(mode, message)
        { "mode" => mode, "fetched" => 0, "stored" => 0, "duplicates" => 0, "failed" => 0, "error" => message }
      end

      def worked?(entry)
        entry["mode"] != "skipped" && !entry.key?("error")
      end

      # No date filter: emails.date is the Date: header, not received time; re-includes unfinished emails so a re-run finishes them.
      def backlog_ids(providers)
        EmailRepository.backlog_ids(providers)
      end

      # A failed ActionRun keeps only error text, not output, so embed the per-provider JSON in the message.
      def failure_message(report, output)
        reasons = report.filter_map { |provider, entry| "#{provider}: #{entry['error'] || entry['mode']}" unless worked?(entry) }
        "Email list failed (#{reasons.join('; ')}). Output: #{output.to_json}"
      end

      def validated_input
        providers = validated_providers
        date_from = parse_date(@date_from, "date_from")
        date_to = parse_date(@date_to, "date_to")
        validate_dates(date_from, date_to)
        [ providers, date_from, date_to ]
      end

      def validated_providers
        providers = Array(@providers).uniq
        raise ArgumentError, "providers must name at least one of #{Emails::PROVIDER_NAMES.join(', ')}" if providers.empty?

        unknown = providers - Emails::PROVIDER_NAMES
        raise ArgumentError, "unknown providers: #{unknown.join(', ')} (use #{Emails::PROVIDER_NAMES.join(', ')})" if unknown.any?

        providers
      end

      def validate_dates(date_from, date_to)
        raise ArgumentError, "date_to needs date_from" if date_to && !date_from
        raise ArgumentError, "date_from must not be after date_to" if date_from && date_to && date_from > date_to

        reject_future("date_from", date_from)
        reject_future("date_to", date_to)
      end

      def reject_future(field, date)
        raise ArgumentError, "#{field} must not be in the future" if date && date > Date.current
      end

      def parse_date(value, field)
        return value if value.is_a?(Date)
        return nil if value.blank?

        raise ArgumentError, "#{field} must be a date like 2026-03-31" unless value.to_s.match?(DATE_FORMAT)

        begin
          Date.iso8601(value.to_s)
        rescue ArgumentError
          raise ArgumentError, "#{field} must be a real date like 2026-03-31"
        end
      end
    end
  end
end

module Orchestration
  module Executors
    # Handles each record independently (with a per-record heartbeat so long steps don't look dead)
    # so steps can later fan out per record (ADR 0023, #241).
    module PerRecord
      ID_LIST = { "type" => "array", "items" => { "type" => "integer" } }.freeze
      FAILED_LIST = {
        "type" => "array",
        "items" => { "type" => "object", "properties" => { "id" => { "type" => "integer" }, "error" => { "type" => "string" } } }
      }.freeze

      private

      def each_record(records, ids, failed)
        in_order(records, ids).each do |record|
          Orchestration::Heartbeat.beat
          yield record
        rescue StandardError => error
          failed << failure(record.id, "#{error.class}: #{error.message}")
        end
      end

      def in_order(records, ids)
        position = ids.uniq.each_with_index.to_h
        records.select { |record| position.key?(record.id) }.sort_by { |record| position.fetch(record.id) }
      end

      def failure(id, message)
        { "id" => id, "error" => message }
      end
    end
  end
end

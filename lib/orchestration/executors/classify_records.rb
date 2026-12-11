module Orchestration
  module Executors
    # Steps 2 and 5 of the Email Ingestion pipeline: classify (Tags::Classify) the pending and failed records among
    # the ids received, and report them as tagged, untagged or failed. Records that are already classified are left
    # alone.
    module ClassifyRecords
      include PerRecord

      CLASSIFY_OUTPUT = {
        tagged: PerRecord::ID_LIST,
        untagged: PerRecord::ID_LIST,
        failed: PerRecord::FAILED_LIST
      }.freeze

      private

      # +repository+ is EmailRepository or DocumentRepository.
      def classify(repository, ids)
        statuses = Hash.new # : Hash[Integer, String]
        failed = Array.new # : Array[json_object]
        each_record(repository.awaiting_classification(ids), ids, failed) do |record|
          statuses[record.id] = classify_one(record, failed)
        end
        { "tagged" => ids_with(statuses, "tagged"), "untagged" => ids_with(statuses, "untagged"), "failed" => failed }
      end

      # The record's new status; a failure is also appended to +failed+.
      def classify_one(record, failed)
        result = Tags::Classify.call(record)
        error = result.error
        failed << failure(record.id, "#{error.class}: #{error.message}") if error
        result.status
      end

      def ids_with(statuses, status)
        statuses.select { |_id, value| value == status }.keys
      end
    end
  end
end

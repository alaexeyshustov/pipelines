module Orchestration
  module Executors
    class AttachmentsIngest
      include Orchestration::Executable
      include PerRecord

      input_schema(email_ids: PerRecord::ID_LIST)
      output_schema(document_ids: PerRecord::ID_LIST, skipped: PerRecord::ID_LIST, failed: PerRecord::FAILED_LIST)

      def self.call(email_ids:, **_kwargs)
        new(email_ids:).execute
      end

      def initialize(email_ids:, **_kwargs)
        @email_ids = email_ids
      end

      def execute
        document_ids = Array.new # : Array[Integer]
        failed = Array.new # : Array[json_object]
        # An email that has documents is not downloaded again, so a failed attachment is not retried (its document, if
        # any, still goes on to steps 5 and 6).
        each_record(EmailRepository.tagged_without_documents(@email_ids), @email_ids, failed) do |email|
          ingest(email, document_ids, failed)
        end
        { "document_ids" => all_document_ids(document_ids), "skipped" => EmailRepository.untagged_ids(@email_ids), "failed" => failed }
      end

      private

      def ingest(email, document_ids, failed)
        result = Document::IngestEmailAttachments.call(email)
        document_ids.concat(result.document_ids)
        result.failed.each { |message| failed << failure(email.id, message) }
      end

      # Includes unfinished_attachment_ids because EmailsList does not re-list emails that are already tagged and embedded (ADR 0023).
      def all_document_ids(new_ids)
        (new_ids + DocumentRepository.attachment_ids_of_tagged(@email_ids) + DocumentRepository.unfinished_attachment_ids).uniq
      end
    end
  end
end

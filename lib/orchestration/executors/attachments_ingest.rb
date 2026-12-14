module Orchestration
  module Executors
    # Step 4 of the Email Ingestion pipeline (ADR 0018): Document::IngestEmailAttachments for each tagged email (Gmail or
    # Yahoo) among the ids that has no document yet (a re-listed email is not downloaded again, so a failed attachment
    # is not retried). Untagged emails are listed as skipped.
    # +document_ids+ holds the documents the service returned, the ones the listed tagged emails already have, and
    # every document of a tagged email that an earlier run left unfinished (pending, failed, or tagged without an embedding for the
    # current model), whichever emails were listed: step 1 does not re-list an email that is tagged and embedded. A
    # failed attachment is reported as { "id" => email id, "error" => "<filename>: <class>: <message>" }.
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

      def all_document_ids(new_ids)
        (new_ids + DocumentRepository.attachment_ids_of_tagged(@email_ids) + DocumentRepository.unfinished_attachment_ids).uniq
      end
    end
  end
end

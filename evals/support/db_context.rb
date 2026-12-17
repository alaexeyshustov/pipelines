require "digest"

module Evals
  module Support
    # Writes a context's documents (a +documents+ list, or the context itself when it is one document) and email to the DB with the context's ids. App configuration is not case data:
    # tags come from the seeds and no Setting is written. Returns the effective thresholds for the artifact.
    module DbContext
      DOCUMENT_COLUMNS = %w[id title text mime_type source].freeze
      EMAIL_COLUMNS = %w[id provider provider_message_id subject from_address date body].freeze

      def self.call(context)
        Tag.seed_defaults!
        write_email(context.data["email"])
        documents(context.data).each { write_document(_1) }
        { tag_threshold: Tag.threshold, dedup_threshold: DocumentDuplicate.threshold }
      end

      def self.documents(data) = data["documents"] || (data.key?("text") ? [ data ] : [])

      def self.write_document(row)
        defaults = { "source" => Document::DRIVE, "mime_type" => "application/pdf" }
        attributes = defaults.merge(row.slice(*DOCUMENT_COLUMNS))
        Document.create!(attributes.merge("checksum" => Digest::SHA256.hexdigest(row.fetch("text"))))
      end

      def self.write_email(row)
        return unless row

        Email.create!(row.slice(*EMAIL_COLUMNS).merge("to_address" => row["to"]))
      end

      private_class_method :documents, :write_document, :write_email
    end
  end
end

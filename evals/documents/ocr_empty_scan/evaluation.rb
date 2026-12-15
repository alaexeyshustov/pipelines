require_relative "../../support/step_evaluation"
require_relative "../../support/db_context"
require_relative "../../support/captures"

module Evals
  module Documents
    module OcrEmptyScan
      # A2: Document::IngestEmailAttachments on an email with a blank scan and a text note. See case.md.
      class Evaluation < Evals::Support::StepEvaluation
        ACCOUNT = "eval@example.com".freeze

        # No evidence for a judge: every criterion is observable from the result (evaluator false).
        Run = Data.define(:failed, :document_ids, :documents, :failures, :pages, :model, :seconds, :metrics) do
          include Evals::Support::Run

          def cost = Evals::Support.ocr_cost(pages)
        end

        case_dir(__dir__)
        evaluator false

        class << self
          # The context's mailbox served through the repo's in-memory adapter; the spec installs it for Emails.
          def adapter
            email = context.data.fetch("email")
            message = email.slice("subject", "to", "date", "body").merge(
              "id" => email.fetch("provider_message_id"), "from" => email.fetch("from_address"), "attachments" => attachments
            )
            Emails::Adapters::FixtureAdapter.new(provider: email.fetch("provider"), mailbox: { "account" => ACCOUNT, "messages" => [ message ] })
          end

          # failed: "<filename>: <ErrorClass>: <message>" strings; documents: hashes with id, title and text.
          def metrics(failed:, document_ids:, documents:, expected: context.expected)
            { empty_reported: Evals::Support.flag(empty_reported?(failed, expected)),
              blank_not_stored: Evals::Support.flag(documents.none? { _1["text"].to_s.strip.empty? }),
              others_ingested: Evals::Support.flag(others_ingested?(documents, document_ids, expected)) }
          end

          # A provider outage is not a quality result: raise so the trial is an :error, not a failed metric.
          # +failures+: document_extraction_failures rows as hashes; a row that is not permanent is transient.
          def raise_on_outage(failures)
            outage = failures.find { !_1.fetch("permanent") }
            raise "OCR provider failed for #{outage["filename"]}: #{outage["error_class"]}: #{outage["message"]}" if outage
          end

          private

          def attachments
            context.data.fetch("attachments").map do |attachment|
              data = attachment["file"] ? context.binread(attachment["file"]) : attachment.fetch("content")
              attachment.slice("id", "filename", "mime_type").merge("data" => data)
            end
          end

          def empty_reported?(failed, expected)
            pattern = Regexp.new(expected.fetch("failed_message_pattern"))
            names = expected.fetch("failed_filenames")
            failed.size == names.size && names.all? { |name| failed.any? { _1.start_with?("#{name}:") && _1.match?(pattern) } }
          end

          def others_ingested?(documents, document_ids, expected)
            expected.fetch("ingested_filenames").all? do |name|
              documents.any? { _1["title"] == name && document_ids.include?(_1["id"]) }
            end
          end
        end

        def setup
          Evals::Support::DbContext.call(context)
        end

        def perform(_input)
          email = Email.find(context.data.dig("email", "id"))
          (result, seconds), events = Evals::Support::Captures.events("ocr.ruby_llm") { timed { Document::IngestEmailAttachments.call(email) } }
          self.class.raise_on_outage(Document::ExtractionFailure.order(:id).as_json)
          outcome(result, events, seconds)
        end

        def assertions
          result.metrics.each { |name, value| assert_equal 1, value, "#{name} does not hold" }
        end

        private

        def outcome(result, events, seconds)
          documents = Document.order(:id).as_json(only: %i[id title text])
          metrics = self.class.metrics(failed: result.failed, document_ids: result.document_ids, documents:)
          Run.new(failed: result.failed, document_ids: result.document_ids, documents:, failures: Document::ExtractionFailure.order(:id).as_json,
                  pages: ocr_pages(events), model: events.filter_map { _1[:response_model] }.first, seconds:, metrics:)
        end

        # Pages Mistral reports for the OCR calls of the step (a failed ingest has no Result#pages to read).
        def ocr_pages(events)
          events.filter_map { _1[:result]&.raw&.dig("usage_info", "pages_processed") }.sum
        end
      end
    end
  end
end

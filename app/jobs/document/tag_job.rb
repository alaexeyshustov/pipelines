class Document::TagJob < ApplicationJob
  queue_as :default

  REQUEUE_AFTER = 1.hour
  TRANSPORT_ERRORS = ApplicationJob::TRANSPORT_ERRORS

  discard_on ActiveRecord::RecordNotFound
  # RubyLLM already retries HTTP-level failures, so only transport errors are re-raised for one outer retry.
  retry_on(*TRANSPORT_ERRORS, wait: 5.seconds, attempts: 2) do |job, error|
    Rails.logger.error("[Document::TagJob] document #{job.arguments.first} transport error after retries: #{error.message}")
  end

  def perform(document_id, force: false)
    error = Tags::Classify.call(Document.find(document_id), force:).error
    return unless error
    raise error if TRANSPORT_ERRORS.any? { |transport| error.is_a?(transport) }

    Rails.logger.error("[Document::TagJob] tagging document #{document_id} failed: #{error.message}")
  end
end

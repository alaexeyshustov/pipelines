class Document::EmbedJob < ApplicationJob
  queue_as :default

  discard_on ActiveRecord::RecordNotFound
  # RubyLLM already retries HTTP-level failures, so an unreachable model server gets one outer retry.
  retry_on RubyLLM::ConnectionError, wait: :polynomially_longer, attempts: 2 do |job, error|
    Rails.logger.error("[Document::EmbedJob] document #{job.arguments.first} not embedded after retries: #{error.message}")
  end

  def perform(document_id)
    Embeddings::Embed.call([ Document.find(document_id) ])
    Document::DetectDuplicatesJob.perform_later(document_id)
  end
end

class Email::EmbedJob < ApplicationJob
  queue_as :default

  discard_on ActiveRecord::RecordNotFound
  # RubyLLM already retries HTTP-level failures, so an unreachable model server gets one outer retry.
  retry_on RubyLLM::ConnectionError, wait: :polynomially_longer, attempts: 2 do |job, error|
    Rails.logger.error("[Email::EmbedJob] email #{job.arguments.first} not embedded after retries: #{error.message}")
  end

  def perform(email_id)
    Embeddings::Embed.call([ Email.find(email_id) ])
  end
end

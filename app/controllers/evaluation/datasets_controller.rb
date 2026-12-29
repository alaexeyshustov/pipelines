module Evaluation
  class DatasetsController < ApplicationController
    def generate
      SyntheticDatasetJob.perform_later(**generation_job_params)
      render turbo_stream: turbo_stream.update("dataset-pending", html: generation_started_html)
    rescue StandardError => e
      render turbo_stream: turbo_stream.update("dataset-pending", html: inline_error_html(e.message)),
             status: :unprocessable_content
    end

    private

    def generation_job_params
      permitted = params.permit(:draft_token, :agent_name, :dataset_name, :count, :hints)
      {
        draft_token:  permitted[:draft_token],
        agent_name:   permitted[:agent_name],
        dataset_name: permitted[:dataset_name],
        count:        permitted[:count],
        hints:        permitted[:hints]
      }
    end

    def generation_started_html
      '<p class="text-xs text-indigo-600">✓ Generation started — this may take a moment.</p>'.html_safe
    end

    def inline_error_html(message)
      helpers.tag.p("Error: #{message}", class: "text-xs text-red-600")
    end
  end
end

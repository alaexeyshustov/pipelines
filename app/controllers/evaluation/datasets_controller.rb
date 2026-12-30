module Evaluation
  class DatasetsController < ApplicationController
    QUALITY_REQUEST_WINDOW = 15.minutes

    def index
      @rows = DatasetIndexQuery.call.rows
    end

    def show
      @dataset = Dataset.find(params[:id])
      @state = quality_state(@dataset)
      @experiments_since = experiments_since(@dataset)
    end

    def quality
      dataset = Dataset.find(params[:id])
      return redirect_to(evaluation_dataset_path(dataset), notice: "Quality check already queued.") unless claim_quality_request(dataset)

      DatasetQualityJob.perform_later(dataset.id)
      redirect_to evaluation_dataset_path(dataset), notice: "Quality check queued."
    end

    def generate
      SyntheticDatasetJob.perform_later(**generation_job_params)
      render turbo_stream: turbo_stream.update("dataset-pending", html: generation_started_html)
    rescue StandardError => e
      render turbo_stream: turbo_stream.update("dataset-pending", html: inline_error_html(e.message)),
             status: :unprocessable_content
    end

    private

    # One atomic UPDATE: only the request that moves the marker out of the window enqueues.
    def claim_quality_request(dataset)
      Dataset.where(id: dataset.id)
             .where("quality_requested_at IS NULL OR quality_requested_at <= ?", QUALITY_REQUEST_WINDOW.ago)
             .update_all(quality_requested_at: Time.current) == 1
    end

    def quality_state(dataset)
      return :not_computed unless dataset.quality_computed?

      dataset.quality_stale? ? :stale : :fresh
    end

    def experiments_since(dataset)
      computed_at = dataset.quality_computed_at
      return 0 unless computed_at

      dataset.experiments.where(created_at: computed_at..).count
    end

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

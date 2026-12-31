module Evaluation
  class DatasetQualityJob < ApplicationJob
    queue_as :default

    REPORT_VERSION = 1

    discard_on ActiveRecord::RecordNotFound

    def perform(dataset_id)
      dataset = Evaluation::Dataset.find(dataset_id)
      digest = dataset.samples_digest
      report = Evaluation::DatasetQuality.call(dataset: dataset, semantic: true)

      dataset.update!(
        quality_report:         JSON.parse(report.to_h.merge(version: REPORT_VERSION).to_json),
        quality_computed_at:    Time.current,
        quality_samples_digest: digest,
        quality_requested_at:   nil
      )
    rescue StandardError
      dataset&.update_column(:quality_requested_at, nil)
      raise
    end
  end
end

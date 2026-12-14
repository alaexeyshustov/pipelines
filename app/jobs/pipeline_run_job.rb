class PipelineRunJob < ApplicationJob
  # Another worker holds the run. It either finishes meanwhile (the retry is then a no-op) or goes stale and the retry
  # takes the run over; after the last attempt the job is dropped, the run itself is not failed.
  retry_on Orchestration::PipelineRunner::Busy, wait: Orchestration::PipelineRun::STALE_AFTER + 1.minute, attempts: 3 do |job, error|
    Rails.logger.warn("PipelineRunJob gave up on pipeline run #{job.arguments.first}: #{error.message}")
  end
  discard_on Orchestration::PipelineRunner::Superseded

  def perform(pipeline_run_id)
    pipeline_run = Orchestration::PipelineRun.find(pipeline_run_id)
    Orchestration::PipelineRunner.new(pipeline_run).run
  end
end

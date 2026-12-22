module Evaluation
  class SampleJob < ApplicationJob
    queue_as :default

    TRANSPORT_ERRORS = ApplicationJob::TRANSPORT_ERRORS

    # RubyLLM already retries HTTP failures; only connection errors bubble to retry_on.
    retry_on(*TRANSPORT_ERRORS, wait: 5.seconds, attempts: 2) do |job, error|
      Rails.logger.error("[SampleJob] transport error after retries: #{error.message}")
      job.release_slot(*job.arguments)
    end

    def perform(experiment_id, dataset_sample_id)
      experiment = Evaluation::Experiment.find(experiment_id)
      dataset_sample = Evaluation::DatasetSample.find(dataset_sample_id)

      run_sample(experiment, dataset_sample)
      finish_slot(experiment)
    rescue RubyLLM::ConnectionError
      raise
    rescue RubyLLM::Error => e
      Rails.logger.error("[SampleJob] sample #{dataset_sample_id} of experiment #{experiment_id} failed: #{e.message}")
      release_slot(experiment_id, dataset_sample_id)
    end

    # Destroy half-finished samples so only fully graded ones count toward the completion threshold.
    def release_slot(experiment_id, dataset_sample_id)
      experiment = Evaluation::Experiment.find_by(id: experiment_id)
      return unless experiment

      experiment.samples.where(dataset_sample_id: dataset_sample_id).destroy_all
      finish_slot(experiment)
    end

    private

    def run_sample(experiment, dataset_sample)
      Evaluation::UsageScope.call(experiment) do
        sample = experiment.samples.find_by(dataset_sample_id: dataset_sample.id) || new_sample(experiment, dataset_sample)
        grade(experiment, dataset_sample, sample)
      end
    end

    # A failed sampling run is re-raised here, so a transport error reaches retry_on and a RubyLLM::Error releases the slot.
    def new_sample(experiment, dataset_sample)
      result = Evaluation::Sampler.call(experiment: experiment, dataset_sample: dataset_sample, prompt: experiment.prompt)
      result.sample || raise(result.error || ArgumentError.new("Sampler returned no sample"))
    end

    def grade(experiment, dataset_sample, sample)
      return if sample.evaluation_results.exists?

      grades = Evaluation::Grader.call(experiment: experiment, dataset_sample: dataset_sample, sample: sample)
      Evaluation::Grader::ResultWriter.call(grades: grades, experiment: experiment, dataset_sample: dataset_sample,
                                            sample: sample)
    end

    def finish_slot(experiment)
      experiment.with_lock do
        next if experiment.pending_samples_count <= 0

        experiment.decrement!(:pending_samples_count)
        next unless experiment.pending_samples_count.zero?

        experiment.may_complete? ? experiment.complete! : (experiment.fail! if experiment.may_fail?)
      end
    end
  end
end

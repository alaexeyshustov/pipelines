# One evaluation result (with its metric justification) inside an experiment, without spawning extra prompts.
module GradedResults
  def create_graded_result(experiment:, metric_name:, score:)
    dataset_sample = create(:evaluation_dataset_sample, dataset: experiment.dataset)
    sample = create(:evaluation_sample, experiment:, prompt: experiment.prompt, dataset_sample:)
    result = create(:evaluation_evaluation_result, experiment:, sample:, dataset_sample:, score:)
    create(:evaluation_justification, evaluation_result: result, metric_name:)
    result
  end
end

RSpec.configure { |config| config.include GradedResults }

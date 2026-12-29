require "rails_helper"

RSpec.describe Evaluation::SampleDiscriminationQuery do
  def count_queries(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end

  let(:dataset) { create(:evaluation_dataset, agent_name: "Emails::ClassifyAgent") }
  let(:prompt) { create(:orchestration_prompt, name: "Emails::ClassifyAgent") }
  let(:dataset_sample) { create(:evaluation_dataset_sample, dataset:) }

  def experiment(status: :completed, model: "m", dataset: self.dataset, prompt: self.prompt)
    create(:evaluation_experiment, dataset:, prompt:, status:, sample_model: model)
  end

  def result_for(experiment, dataset_sample: self.dataset_sample, passed: true, prompt: experiment.prompt)
    sample = create(:evaluation_sample, experiment:, prompt:, dataset_sample:)
    create(:evaluation_evaluation_result, sample:, dataset_sample:, experiment:, passed:)
  end

  def rows = described_class.call(dataset:).rows

  describe ".call" do
    it "returns one row per metric result with the variant keys" do
      exp = experiment(model: "gpt-x")
      result_for(exp, passed: false)
      result_for(exp, passed: nil)

      expect(rows).to contain_exactly(
        { dataset_sample_id: dataset_sample.id, prompt_id: prompt.id, sample_model: "gpt-x", experiment_id: exp.id, passed: false },
        { dataset_sample_id: dataset_sample.id, prompt_id: prompt.id, sample_model: "gpt-x", experiment_id: exp.id, passed: nil }
      )
    end

    it "takes the prompt from the sample, not the experiment" do
      other = create(:orchestration_prompt, name: "Emails::ClassifyAgent")
      result_for(experiment, prompt: other)

      expect(rows.pluck(:prompt_id)).to eq([ other.id ])
    end

    it "keeps a nil sample model" do
      result_for(experiment(model: nil))

      expect(rows.pluck(:sample_model)).to eq([ nil ])
    end

    it "ignores experiments that are not completed" do
      %i[pending running failed].each { |status| result_for(experiment(status:)) }

      expect(rows).to eq([])
    end

    it "ignores other datasets' experiments" do
      other = create(:evaluation_dataset)
      result_for(experiment(dataset: other), dataset_sample: create(:evaluation_dataset_sample, dataset: other))

      expect(rows).to eq([])
    end

    it "ignores results of retired dataset samples" do
      retired = create(:evaluation_dataset_sample, dataset:, retired_at: Time.current)
      result_for(experiment, dataset_sample: retired)

      expect(rows).to eq([])
    end

    it "issues the same number of queries for one experiment as for three" do
      result_for(experiment)
      one = count_queries { described_class.call(dataset:) }
      2.times { result_for(experiment(model: "other")) }
      three = count_queries { described_class.call(dataset:) }

      expect(three).to eq(one)
    end
  end
end

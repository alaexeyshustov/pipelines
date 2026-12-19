require "rails_helper"

RSpec.describe Evaluation::PromptScoreQuery do
  def completed_experiment(prompt) = create(:evaluation_experiment, prompt: prompt, status: :completed)

  def count_queries(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end

  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:prompt) { create(:orchestration_prompt, name: agent_name) }

  before do
    create(:evaluation_metric, agent_name: agent_name, name: "accuracy", weight: 3.0)
    create(:evaluation_metric, agent_name: agent_name, name: "tone", weight: 1.0)
  end

  describe ".call" do
    it "scores a prompt by the weighted grade of its latest completed experiment" do
      experiment = completed_experiment(prompt)
      create_graded_result(experiment: experiment, metric_name: "accuracy", score: 1.0)
      create_graded_result(experiment: experiment, metric_name: "tone", score: 0.0)

      score = described_class.call(prompt_ids: [ prompt.id ]).by_prompt.fetch(prompt.id)

      expect(score).to eq(described_class::Score.new(experiment_id: experiment.id, score: 0.75))
    end

    it "uses the experiment with the highest id when several are completed" do
      older = completed_experiment(prompt)
      create_graded_result(experiment: older, metric_name: "accuracy", score: 0.1)
      newer = completed_experiment(prompt)
      create_graded_result(experiment: newer, metric_name: "accuracy", score: 0.9)

      score = described_class.call(prompt_ids: [ prompt.id ]).by_prompt.fetch(prompt.id)

      expect(score).to have_attributes(experiment_id: newer.id, score: be_within(1e-9).of(0.9))
    end

    it "ignores pending, running and failed experiments" do
      done = completed_experiment(prompt)
      create_graded_result(experiment: done, metric_name: "accuracy", score: 0.5)
      %i[pending running failed].each do |status|
        later = create(:evaluation_experiment, prompt: prompt, status: status)
        create_graded_result(experiment: later, metric_name: "accuracy", score: 0.0)
      end

      expect(described_class.call(prompt_ids: [ prompt.id ]).by_prompt.fetch(prompt.id).experiment_id).to eq(done.id)
    end

    it "leaves out prompts without a completed experiment" do
      create(:evaluation_experiment, prompt: prompt, status: :running)
      expect(described_class.call(prompt_ids: [ prompt.id ]).by_prompt).to eq({})
    end

    it "scores nil for a completed experiment without results" do
      experiment = completed_experiment(prompt)
      expect(described_class.call(prompt_ids: [ prompt.id ]).by_prompt).to eq({ prompt.id => described_class::Score.new(experiment_id: experiment.id, score: nil) })
    end

    it "counts the results of an inactive metric" do
      create(:evaluation_metric, agent_name: agent_name, name: "legacy", weight: 1.0, active: false)
      experiment = completed_experiment(prompt)
      create_graded_result(experiment: experiment, metric_name: "accuracy", score: 1.0)
      create_graded_result(experiment: experiment, metric_name: "legacy", score: 0.0)

      score = described_class.call(prompt_ids: [ prompt.id ]).by_prompt.fetch(prompt.id).score

      expect(score).to be_within(1e-9).of(0.75)
    end

    it "ignores results of a deleted metric" do
      experiment = completed_experiment(prompt)
      create_graded_result(experiment: experiment, metric_name: "accuracy", score: 0.5)
      create_graded_result(experiment: experiment, metric_name: "deleted", score: 1.0)

      expect(described_class.call(prompt_ids: [ prompt.id ]).by_prompt.fetch(prompt.id).score).to eq(0.5)
    end

    it "matches the Overall grade shown on the experiment page" do
      experiment = completed_experiment(prompt)
      create_graded_result(experiment: experiment, metric_name: "accuracy", score: 0.9)
      create_graded_result(experiment: experiment, metric_name: "accuracy", score: 0.7)
      create_graded_result(experiment: experiment, metric_name: "tone", score: 0.2)
      metrics = Evaluation::Metric.for_agent(agent_name).order(:name).to_a
      page = Evaluation::ExperimentDetailComponent.new(experiment: experiment, metrics: metrics, sample_count: 3)

      score = described_class.call(prompt_ids: [ prompt.id ]).by_prompt.fetch(prompt.id).score

      expect(score).to be_within(1e-9).of(page.overall_avg)
    end

    it "keys metrics by each prompt's own agent" do
      other = create(:orchestration_prompt, name: "Other::Agent")
      create(:evaluation_metric, agent_name: "Other::Agent", name: "accuracy", weight: 1.0)
      create(:evaluation_metric, agent_name: "Other::Agent", name: "tone", weight: 1.0)
      [ prompt, other ].each do |p|
        experiment = completed_experiment(p)
        create_graded_result(experiment: experiment, metric_name: "accuracy", score: 1.0)
        create_graded_result(experiment: experiment, metric_name: "tone", score: 0.0)
      end

      scores = described_class.call(prompt_ids: [ prompt.id, other.id ]).by_prompt

      expect(scores.transform_values(&:score)).to eq({ prompt.id => 0.75, other.id => 0.5 })
    end

    it "returns an empty result without querying when given no prompt ids" do
      result = nil
      queries = count_queries { result = described_class.call(prompt_ids: []) }
      expect(result.by_prompt).to eq({})
      expect(queries).to eq(0)
    end

    it "issues the same number of queries for one prompt as for three" do
      prompts = [ prompt, create(:orchestration_prompt, name: "B::Agent"), create(:orchestration_prompt, name: "C::Agent") ]
      prompts.each do |p|
        create(:evaluation_metric, agent_name: p.name, name: "accuracy") unless p == prompt
        experiment = completed_experiment(p)
        create_graded_result(experiment: experiment, metric_name: "accuracy", score: 0.5)
      end

      one = count_queries { described_class.call(prompt_ids: [ prompts.first.id ]) }
      three = count_queries { described_class.call(prompt_ids: prompts.map(&:id)) }

      expect(three).to eq(one)
    end
  end
end

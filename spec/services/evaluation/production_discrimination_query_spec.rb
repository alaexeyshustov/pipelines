require "rails_helper"

RSpec.describe "Evaluation::ProductionDiscriminationQuery" do
  # Contract: call(dataset:) -> Result(dataset_ids:, rows:)
  #   dataset_ids: ids (ascending) of the agent's production datasets: source "db", same agent_name, not `dataset`,
  #                with at least one active sample that has a source_run_id. Empty for a nil agent_name.
  #   rows:        SampleDiscriminationQuery rows over all active samples of those datasets, completed experiments only.
  def count_queries(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end

  let(:described_class) { Evaluation::ProductionDiscriminationQuery }
  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:dataset) { create(:evaluation_dataset, agent_name:) }
  let(:prompt) { create(:orchestration_prompt, name: agent_name) }
  let(:run_ids) { (7..).each }
  let(:production) { create(:evaluation_dataset, agent_name:, source: "db") }

  def seeded_sample(dataset = production, **attrs)
    create(:evaluation_dataset_sample, dataset:, source_run_id: run_ids.next, **attrs)
  end

  def graded(dataset_sample, status: :completed, model: "m", passed: true)
    experiment = create(:evaluation_experiment, dataset: dataset_sample.dataset, prompt:, status:, sample_model: model)
    run = create(:evaluation_sample, experiment:, prompt:, dataset_sample:)
    create(:evaluation_evaluation_result, sample: run, dataset_sample:, experiment:, passed:)
    experiment
  end

  def result = described_class.call(dataset:)

  it "returns the production dataset ids and the rows of their completed experiments", :aggregate_failures do
    sample = seeded_sample
    experiment = graded(sample, model: "gpt-x", passed: false)

    expect(result.dataset_ids).to eq([ production.id ])
    expect(result.rows).to eq([ { dataset_sample_id: sample.id, prompt_id: prompt.id, sample_model: "gpt-x",
                                  experiment_id: experiment.id, passed: false } ])
  end

  it "includes the production dataset's samples without a source_run_id" do
    seeded_sample
    plain = create(:evaluation_dataset_sample, dataset: production, source_run_id: nil)
    graded(plain)

    expect(result.rows.pluck(:dataset_sample_id)).to eq([ plain.id ])
  end

  it "reads every production dataset of the agent", :aggregate_failures do
    graded(seeded_sample)
    other = create(:evaluation_dataset, agent_name:, source: "db")
    graded(seeded_sample(other))

    expect(result.dataset_ids).to eq([ production.id, other.id ])
    expect(result.rows.size).to eq(2)
  end

  it "ignores experiments that are not completed" do
    sample = seeded_sample
    %i[pending running failed].each { |status| graded(sample, status:) }

    expect(result.rows).to eq([])
  end

  it "ignores retired samples" do
    seeded_sample
    graded(seeded_sample(retired_at: Time.current))

    expect(result.rows).to eq([])
  end

  it "excludes the dataset itself" do
    own = create(:evaluation_dataset, agent_name:, source: "db")
    graded(seeded_sample(own))

    expect(described_class.call(dataset: own)).to have_attributes(dataset_ids: [], rows: [])
  end

  it "is not fooled by datasets that are not production", :aggregate_failures do
    graded(seeded_sample(create(:evaluation_dataset, agent_name:, source: "file")))
    graded(seeded_sample(create(:evaluation_dataset, agent_name: "Other::Agent", source: "db")))
    graded(create(:evaluation_dataset_sample, dataset: create(:evaluation_dataset, agent_name:, source: "db"), source_run_id: nil))

    expect(result).to have_attributes(dataset_ids: [], rows: [])
  end

  it "does not count a dataset whose only seeded sample is retired" do
    graded(seeded_sample(retired_at: Time.current))

    expect(result.dataset_ids).to eq([])
  end

  it "returns nothing for a dataset without an agent_name" do
    seeded_sample(create(:evaluation_dataset, agent_name: nil, source: "db"))

    expect(described_class.call(dataset: create(:evaluation_dataset, agent_name: nil))).to have_attributes(dataset_ids: [], rows: [])
  end

  it "issues the same number of queries for one production dataset as for three" do
    graded(seeded_sample)
    dataset
    one = count_queries { described_class.call(dataset:) }
    2.times { graded(seeded_sample(create(:evaluation_dataset, agent_name:, source: "db")), model: "other") }
    three = count_queries { described_class.call(dataset:) }

    expect(three).to eq(one)
  end

  it "leaves SampleDiscriminationQuery.call(dataset:) reading only the dataset itself" do
    graded(seeded_sample)

    expect(Evaluation::SampleDiscriminationQuery.call(dataset:).rows).to eq([])
  end
end

require "rails_helper"

RSpec.describe Evaluation::ExperimentMeasurementsQuery do
  let(:experiment) { create(:evaluation_experiment) }
  let(:other) { create(:evaluation_experiment) }

  def sample_for(owner, **measurements)
    create(:evaluation_sample, experiment: owner, **measurements)
  end

  def measurements(*experiments)
    described_class.call(experiment_ids: experiments.map(&:id)).by_experiment
  end

  it "computes nearest-rank p50/p95 over the measured durations" do
    (1..20).each { |i| sample_for(experiment, duration_ms: i * 100, cost: BigDecimal("0.01")) }

    expect(measurements(experiment)[experiment.id]).to have_attributes(p50_ms: 1000, p95_ms: 1900, measured_count: 20)
  end

  it "sums known costs and averages them over priced samples" do
    sample_for(experiment, duration_ms: 100, cost: BigDecimal("0.01"))
    sample_for(experiment, duration_ms: 200, cost: BigDecimal("0.03"))

    expect(measurements(experiment)[experiment.id]).to have_attributes(
      total_cost: BigDecimal("0.04"), mean_cost: BigDecimal("0.02"), cost_partial: false
    )
  end

  it "skips samples without a duration (pre-migration samples)" do
    sample_for(experiment, duration_ms: 100, cost: BigDecimal("0.01"))
    sample_for(experiment, duration_ms: nil, cost: BigDecimal("5"))

    expect(measurements(experiment)[experiment.id]).to have_attributes(
      measured_count: 1, p50_ms: 100, total_cost: BigDecimal("0.01")
    )
  end

  it "sums known costs and flags cost_partial when some measured samples are unpriced" do
    sample_for(experiment, duration_ms: 100, cost: BigDecimal("0.02"))
    sample_for(experiment, duration_ms: 300, cost: nil)

    expect(measurements(experiment)[experiment.id]).to have_attributes(
      measured_count: 2, total_cost: BigDecimal("0.02"), mean_cost: BigDecimal("0.02"), cost_partial: true
    )
  end

  it "has nil total and mean cost, and is partial, when no measured sample is priced" do
    sample_for(experiment, duration_ms: 100, cost: nil)

    expect(measurements(experiment)[experiment.id]).to have_attributes(
      p50_ms: 100, total_cost: nil, mean_cost: nil, cost_partial: true
    )
  end

  it "maps an experiment without samples to EMPTY" do
    expect(measurements(experiment)[experiment.id]).to equal(described_class::EMPTY)
  end

  it "maps an experiment whose samples are all unmeasured to EMPTY" do
    sample_for(experiment, duration_ms: nil)

    expect(measurements(experiment)[experiment.id]).to equal(described_class::EMPTY)
  end

  it "has a frozen EMPTY without measurements" do
    expect(described_class::EMPTY).to be_frozen.and have_attributes(
      p50_ms: nil, p95_ms: nil, total_cost: nil, mean_cost: nil, measured_count: 0, cost_partial: false
    )
  end

  it "has no error member on its Result" do
    expect(described_class::Result.members).to eq([ :by_experiment ])
  end

  it "returns separate values for two experiments in one call" do
    sample_for(experiment, duration_ms: 100, cost: BigDecimal("0.01"))
    sample_for(other, duration_ms: 900, cost: BigDecimal("0.5"))
    sample_for(other, duration_ms: 700, cost: nil)

    result = measurements(experiment, other)

    expect(result[experiment.id]).to have_attributes(p50_ms: 100, total_cost: BigDecimal("0.01"), cost_partial: false)
    expect(result[other.id]).to have_attributes(p50_ms: 700, p95_ms: 900, total_cost: BigDecimal("0.5"), cost_partial: true)
  end

  it "reads in one query" do
    sample_for(experiment, duration_ms: 100, cost: BigDecimal("0.01"))
    sample_for(other, duration_ms: 200, cost: nil)
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      described_class.call(experiment_ids: [ experiment.id, other.id ])
    end

    expect(queries.size).to eq(1)
  end
end

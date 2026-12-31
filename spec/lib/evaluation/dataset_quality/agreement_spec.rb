require "rails_helper"

RSpec.describe "Evaluation::DatasetQuality::Agreement" do
  # Contract: Agreement.call(rows:, production_rows:) -> Hash. Pure; no DB.
  #
  # rows / production_rows are SampleDiscriminationQuery rows:
  #   { dataset_sample_id:, prompt_id:, sample_model:, experiment_id:, passed: }
  # A variant is (prompt_id, sample_model). Its pass rate is pass / (pass + fail) over its per-experiment,
  # per-sample verdicts (Discrimination's rule: a verdict fails if any non-nil passed is false, passes if at
  # least one is graded and all graded are true, and is dropped when nothing is graded). A variant with no verdict
  # is not graded. Shared variants are graded in both row sets.
  #
  # Fewer than 3 shared variants:
  #   { status: "insufficient", shared_variants: n, pairs: 0, agreeing_pairs: 0, ties: 0, agreement: nil }
  # Otherwise every pair of shared variants is compared. A pair with equal rates in either set is a tie: counted in
  # `ties`, left out of `pairs`. `pairs` counts comparable pairs; a pair agrees when both sets order it alike.
  #   { status: "ok", shared_variants:, pairs:, agreeing_pairs:, ties:, agreement: (agreeing / pairs).round(2) }
  # `agreement` is nil when no pair is comparable.
  #
  # Rates are compared exactly (1/3 equals 2/6), not as rounded floats.

  # rates: { variant_model => [passed, ...] }, one sample (and one experiment per model) each. Variants share prompt 1.
  def rows_for(rates, sample_offset: 0)
    rates.each_with_index.flat_map do |(model, passes), index|
      passes.each_with_index.map do |passed, n|
        { dataset_sample_id: sample_offset + n + 1, prompt_id: 1, sample_model: model, experiment_id: 100 + index, passed: }
      end
    end
  end

  def pass_share(passes, size = 4) = Array.new(size) { |i| i < passes }

  def check(rows, production_rows) = Evaluation::DatasetQuality::Agreement.call(rows:, production_rows:)

  let(:high) { pass_share(4) }
  let(:mid) { pass_share(2) }
  let(:low) { pass_share(0) }

  it "is fully agreeing when both datasets rank three variants alike", :aggregate_failures do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low })
    prod = rows_for({ "a" => pass_share(3), "b" => pass_share(2), "c" => pass_share(1) }, sample_offset: 50)

    expect(check(ours, prod)).to eq(status: "ok", shared_variants: 3, pairs: 3, agreeing_pairs: 3, ties: 0, agreement: 1.0)
  end

  it "counts a pair ranked in opposite order as not agreeing" do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low })
    prod = rows_for({ "a" => low, "b" => high, "c" => mid }, sample_offset: 50)

    expect(check(ours, prod)).to eq(status: "ok", shared_variants: 3, pairs: 3, agreeing_pairs: 1, ties: 0, agreement: 0.33)
  end

  it "rounds agreement to two decimals" do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low, "d" => pass_share(1) })
    prod = rows_for({ "a" => high, "b" => mid, "c" => pass_share(1), "d" => low }, sample_offset: 50)

    expect(check(ours, prod)).to include(pairs: 6, agreeing_pairs: 5, agreement: 0.83)
  end

  it "rounds a repeating rate instead of truncating it" do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low })
    prod = rows_for({ "a" => high, "b" => low, "c" => mid }, sample_offset: 50)

    expect(check(ours, prod)).to include(pairs: 3, agreeing_pairs: 2, agreement: 0.67)
  end

  it "leaves a pair tied in this dataset out of the comparable pairs", :aggregate_failures do
    ours = rows_for({ "a" => high, "b" => mid, "c" => pass_share(2) })
    prod = rows_for({ "a" => high, "b" => pass_share(3), "c" => mid }, sample_offset: 50)

    expect(check(ours, prod)).to include(pairs: 2, agreeing_pairs: 2, ties: 1, agreement: 1.0)
  end

  it "leaves a pair tied in production out of the comparable pairs" do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low })
    prod = rows_for({ "a" => high, "b" => high, "c" => low }, sample_offset: 50)

    expect(check(ours, prod)).to include(pairs: 2, agreeing_pairs: 2, ties: 1, agreement: 1.0)
  end

  it "counts a pair tied in both datasets once" do
    ours = rows_for({ "a" => high, "b" => mid, "c" => mid })
    prod = rows_for({ "a" => high, "b" => mid, "c" => mid }, sample_offset: 50)

    expect(check(ours, prod)).to include(pairs: 2, ties: 1)
  end

  it "reports a nil agreement when every pair is a tie", :aggregate_failures do
    ours = rows_for({ "a" => mid, "b" => mid, "c" => mid })
    prod = rows_for({ "a" => high, "b" => mid, "c" => low }, sample_offset: 50)

    expect(check(ours, prod)).to eq(status: "ok", shared_variants: 3, pairs: 0, agreeing_pairs: 0, ties: 3, agreement: nil)
  end

  it "compares rates exactly, so one third equals two sixths" do
    ours = rows_for({ "a" => pass_share(1, 3), "b" => pass_share(2, 6), "c" => low })
    prod = rows_for({ "a" => high, "b" => mid, "c" => low }, sample_offset: 50)

    expect(check(ours, prod)).to include(pairs: 2, ties: 1)
  end

  describe "insufficient" do
    it "is insufficient with two shared variants", :aggregate_failures do
      ours = rows_for({ "a" => high, "b" => low })
      prod = rows_for({ "a" => high, "b" => low }, sample_offset: 50)

      expect(check(ours, prod)).to eq(status: "insufficient", shared_variants: 2, pairs: 0, agreeing_pairs: 0, ties: 0, agreement: nil)
    end

    it "is insufficient for empty rows" do
      expect(check([], [])).to include(status: "insufficient", shared_variants: 0, agreement: nil)
    end

    it "counts only variants graded in both datasets" do
      ours = rows_for({ "a" => high, "b" => mid, "c" => low, "only_ours" => high })
      prod = rows_for({ "a" => high, "b" => mid, "only_prod" => low }, sample_offset: 50)

      expect(check(ours, prod)).to include(status: "insufficient", shared_variants: 2)
    end
  end

  describe "variants" do
    it "tells variants apart by prompt as well as model", :aggregate_failures do
      ours = [ 1, 2, 3 ].flat_map { |prompt| rows_for({ "m" => pass_share(prompt) }).map { |r| r.merge(prompt_id: prompt, experiment_id: 100 + prompt) } }
      prod = [ 1, 2, 3 ].flat_map { |prompt| rows_for({ "m" => pass_share(prompt) }, sample_offset: 50).map { |r| r.merge(prompt_id: prompt, experiment_id: 200 + prompt) } }

      expect(check(ours, prod)).to include(status: "ok", shared_variants: 3, agreement: 1.0)
    end

    it "keeps a nil sample model as its own variant" do
      ours = rows_for({ "a" => high, nil => mid, "c" => low })
      prod = rows_for({ "a" => high, nil => mid, "c" => low }, sample_offset: 50)

      expect(check(ours, prod)).to include(status: "ok", shared_variants: 3, agreement: 1.0)
    end
  end

  describe "verdicts" do
    it "drops ungraded results, and a variant with none is not graded", :aggregate_failures do
      ours = rows_for({ "a" => high, "b" => mid, "c" => low, "d" => [ nil, nil ] })
      prod = rows_for({ "a" => high, "b" => mid, "c" => low, "d" => high }, sample_offset: 50)

      expect(check(ours, prod)).to include(status: "ok", shared_variants: 3)
    end

    it "fails a sample verdict when any metric in the experiment failed" do
      # a: samples 1,2 both pass on every metric = 1.0; b: sample 1 mixed metrics (fail), sample 2 pass = 0.5; c: 0.0
      metric_rows = [ { dataset_sample_id: 1, passed: true }, { dataset_sample_id: 1, passed: false }, { dataset_sample_id: 2, passed: true } ]
      ours = rows_for({ "a" => high, "c" => low }) +
             metric_rows.map { |r| r.merge(prompt_id: 1, sample_model: "b", experiment_id: 150) }
      prod = rows_for({ "a" => high, "b" => mid, "c" => low }, sample_offset: 50)

      expect(check(ours, prod)).to include(pairs: 3, agreeing_pairs: 3, agreement: 1.0)
    end

    it "passes a sample verdict that has a nil metric next to true ones" do
      ours = rows_for({ "a" => high, "c" => low }) +
             [ { dataset_sample_id: 1, passed: true }, { dataset_sample_id: 1, passed: nil }, { dataset_sample_id: 2, passed: false } ]
               .map { |r| r.merge(prompt_id: 1, sample_model: "b", experiment_id: 150) }
      prod = rows_for({ "a" => high, "b" => mid, "c" => low }, sample_offset: 50)

      expect(check(ours, prod)).to include(pairs: 3, agreeing_pairs: 3)
    end

    it "pools verdicts across a variant's experiments" do
      # b: experiment 1 passes both samples, experiment 2 fails both -> 2 of 4 = 0.5
      sample_ids = [ 1, 2 ]
      b_rows = [ [ 150, true ], [ 151, false ] ].flat_map do |experiment, passed|
        sample_ids.map { |sample| { dataset_sample_id: sample, prompt_id: 1, sample_model: "b", experiment_id: experiment, passed: } }
      end
      ours = rows_for({ "a" => high, "c" => low }) + b_rows
      prod = rows_for({ "a" => high, "b" => mid, "c" => low }, sample_offset: 50)

      expect(check(ours, prod)).to include(pairs: 3, agreeing_pairs: 3)
    end
  end

  it "does not depend on row order", :aggregate_failures do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low })
    prod = rows_for({ "a" => low, "b" => mid, "c" => high }, sample_offset: 50)

    expect(check(ours.reverse, prod.shuffle(random: Random.new(1)))).to eq(check(ours, prod))
  end

  it "does not change its inputs" do
    ours = rows_for({ "a" => high, "b" => mid, "c" => low }).freeze
    prod = rows_for({ "a" => high, "b" => mid, "c" => low }, sample_offset: 50).freeze

    expect { check(ours, prod) }.not_to raise_error
  end
end

require "rails_helper"

RSpec.describe Evaluation::DatasetQuality::Discrimination do
  # rows: [{dataset_sample_id:, prompt_id:, sample_model:, experiment_id:, passed:}] (one per metric result)
  def row(sample, experiment, passed, prompt: 1, model: "m#{experiment / 10}")
    { dataset_sample_id: sample, prompt_id: prompt, sample_model: model, experiment_id: experiment, passed: }
  end

  def check(rows, sample_ids: [ 1, 2 ]) = described_class.call(rows:, sample_ids:)

  let(:two_variants) do
    # variants are told apart by model: experiments 10-19 run "m1", 20-29 "m2"
    [ row(1, 10, true), row(1, 20, true), row(2, 10, true), row(2, 20, false) ]
  end

  describe ".call" do
    it "labels samples passed by every variant, failed by every variant and mixed" do
      rows = two_variants + [ row(3, 10, false), row(3, 20, false) ]

      expect(check(rows, sample_ids: [ 1, 2, 3 ])).to include(
        status: "ok", experiments: 2, variants: 2,
        labels: { always_pass: [ 1 ], always_fail: [ 3 ], mixed: [ 2 ], ungraded: [] }, inconsistent: []
      )
    end

    it "fails a sample in an experiment when any metric failed" do
      rows = [ row(1, 10, true), row(1, 10, false), row(1, 20, true) ]

      expect(check(rows, sample_ids: [ 1 ])[:labels]).to include(mixed: [ 1 ])
    end

    it "passes a sample when at least one metric graded and all graded passed, ignoring nil" do
      rows = [ row(1, 10, true), row(1, 10, nil), row(1, 20, true) ]

      expect(check(rows, sample_ids: [ 1 ])[:labels]).to include(always_pass: [ 1 ])
    end

    it "treats an all-nil sample as absent from that variant" do
      rows = [ row(1, 10, nil), row(1, 10, nil), row(1, 20, true) ]

      expect(check(rows, sample_ids: [ 1 ])[:labels]).to include(ungraded: [ 1 ])
    end

    it "labels a sample without rows as ungraded" do
      expect(check(two_variants, sample_ids: [ 1, 2, 9 ])[:labels]).to include(ungraded: [ 9 ])
    end

    it "lets the majority of repeats in one variant decide" do
      rows = [ row(1, 10, true), row(1, 11, true), row(1, 12, false), row(1, 20, false) ]

      expect(check(rows, sample_ids: [ 1 ])).to include(variants: 2, labels: include(mixed: [ 1 ]), inconsistent: [])
    end

    it "does not count ungraded repeats as votes" do
      rows = [ row(1, 10, true), row(1, 11, nil), row(1, 12, nil), row(1, 20, true) ]

      expect(check(rows, sample_ids: [ 1 ])[:labels]).to include(always_pass: [ 1 ])
    end

    it "marks a tied variant inconsistent for that sample and drops it" do
      rows = [ row(1, 10, true), row(1, 11, false), row(1, 20, true), row(1, 30, true, model: "n") ]

      expect(check(rows, sample_ids: [ 1 ])).to include(labels: include(always_pass: [ 1 ]), inconsistent: [ 1 ])
    end

    it "labels a sample ungraded when a tie leaves fewer than two grading variants" do
      rows = [ row(1, 10, true), row(1, 11, false), row(1, 20, true) ]

      expect(check(rows, sample_ids: [ 1 ])).to include(labels: include(ungraded: [ 1 ]), inconsistent: [ 1 ])
    end

    it "treats a different prompt id or sample model as a different variant" do
      rows = [ row(1, 10, true), row(1, 20, true, prompt: 2, model: "m1"), row(1, 30, true, model: nil) ]

      expect(check(rows, sample_ids: [ 1 ])).to include(variants: 3, labels: include(always_pass: [ 1 ]))
    end

    it "is insufficient with fewer than two variants but still labels every sample ungraded" do
      rows = [ row(1, 10, true), row(2, 10, false), row(1, 11, true) ]

      expect(check(rows)).to eq(
        status: "insufficient", experiments: 2, variants: 1,
        labels: { always_pass: [], always_fail: [], mixed: [], ungraded: [ 1, 2 ] }, inconsistent: []
      )
    end

    it "is insufficient with no rows" do
      expect(check([])).to include(status: "insufficient", experiments: 0, variants: 0)
    end
  end
end

module Evaluation
  class DatasetQualityComponentPreview < ViewComponent::Preview
    REPORT = {
      "version" => 1, "sample_count" => 4,
      "validity" => { "status" => "checked", "valid" => 3, "total" => 4,
                      "invalid" => [ { "sample_id" => 12, "error" => "missing required property: email" } ] },
      "duplicates" => { "exact" => [ { "sample_ids" => [ 1, 2 ] } ], "conflicting" => [], "cross_dataset" => nil },
      "discrimination" => { "status" => "ok", "experiments" => 3, "variants" => 2,
                            "labels" => { "always_pass" => [ 1 ], "always_fail" => [ 3 ], "mixed" => [ 4 ], "ungraded" => [ 2 ] },
                            "inconsistent" => [] },
      "near_duplicates" => { "status" => "ok", "pairs" => [ { "sample_ids" => [ 1, 2 ], "similarity" => 0.9731 } ] },
      "diversity" => { "status" => "ok", "mean_distance" => 0.4123, "samples" => 4 },
      "realism" => { "status" => "ok", "mean" => 0.8123, "min" => 0.5512, "least_realistic" => [ 3, 4 ] },
      "agreement" => { "status" => "ok", "shared_variants" => 4, "pairs" => 5, "agreeing_pairs" => 4, "ties" => 1, "agreement" => 0.8 }
    }.freeze

    def fresh
      render(component(:fresh, 0, REPORT, 1.hour.ago))
    end

    def stale
      render(component(:stale, 3, REPORT, 2.days.ago))
    end

    def not_computed
      render(component(:not_computed, 0, nil, nil))
    end

    private

    def component(state, experiments_since, report, computed_at)
      dataset = Evaluation::Dataset.new(id: 1, name: "Gate", quality_report: report, quality_computed_at: computed_at)
      Evaluation::DatasetQualityComponent.new(dataset: dataset, state: state, experiments_since: experiments_since)
    end
  end
end

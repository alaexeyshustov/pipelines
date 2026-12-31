require "rails_helper"

RSpec.describe Evaluation::DatasetQualityComponent, type: :component do
  subject(:rendered) do
    render_inline(described_class.new(dataset: dataset, state: state, experiments_since: experiments_since))
  end

  let(:state) { :fresh }
  let(:experiments_since) { 0 }
  let(:computed_at) { Time.zone.local(2026, 12, 29, 10, 30) }
  let(:report) do
    {
      "version" => 1,
      "dataset_id" => 1,
      "sample_count" => 4,
      "validity" => { "status" => "checked", "valid" => 3, "total" => 4,
                      "invalid" => [ { "sample_id" => 12, "error" => "missing required property: email" } ] },
      "duplicates" => { "exact" => [ { "sample_ids" => [ 1, 2 ] } ],
                        "conflicting" => [ { "sample_ids" => [ 3, 4 ] } ],
                        "cross_dataset" => [ { "sample_id" => 5, "other" => [ { "dataset_id" => 9, "sample_id" => 77 } ] } ] },
      "discrimination" => { "status" => "ok", "experiments" => 3, "variants" => 2,
                            "labels" => { "always_pass" => [ 1, 2 ], "always_fail" => [ 3 ], "mixed" => [ 4 ], "ungraded" => [] },
                            "inconsistent" => [ 4 ] },
      "near_duplicates" => { "status" => "ok", "pairs" => [ { "sample_ids" => [ 6, 7 ], "similarity" => 0.9731 } ] },
      "diversity" => { "status" => "ok", "mean_distance" => 0.4123, "samples" => 4 },
      "realism" => { "status" => "ok", "mean" => 0.8123, "min" => 0.5512, "least_realistic" => [ 8, 9 ] },
      "coverage" => { "status" => "ok",
                      "hints" => [ { "hint" => "long threads", "covered" => true, "sample_ids" => [ 3, 5 ] },
                                   { "hint" => "non-English subjects", "covered" => false, "sample_ids" => [] } ],
                      "uncovered" => [ "non-English subjects" ] },
      "agreement" => { "status" => "ok", "shared_variants" => 4, "pairs" => 5, "agreeing_pairs" => 4, "ties" => 1, "agreement" => 0.8 }
    }
  end
  let(:dataset) do
    build_stubbed(:evaluation_dataset, id: 42, name: "Gate", quality_report: report, quality_computed_at: computed_at)
  end

  it "renders a Recompute button posting to the quality route", :aggregate_failures do
    form = rendered.css("form[action='/evaluation/datasets/42/quality']")
    expect(form).not_to be_empty
    expect(form.css("button, input[type=submit]").map { |b| b.text.presence || b["value"] }).to include("Recompute")
  end

  it "renders the computed time" do
    expect(rendered.text).to include("2026-12-29")
  end

  it "does not render a stale marker when fresh" do
    expect(rendered.text).not_to include("Stale")
  end

  it "renders the validity finding", :aggregate_failures do
    expect(rendered.text).to include("Validity", "3", "4", "missing required property: email")
    expect(rendered.text).to include("12")
  end

  it "renders exact, conflicting and cross-dataset duplicates", :aggregate_failures do
    expect(rendered.text).to include("Duplicates", "Exact", "Conflicting", "Cross-dataset", "77")
  end

  it "renders discrimination counts per label", :aggregate_failures do
    text = rendered.text
    expect(text).to include("Discrimination", "Always pass", "Always fail", "Mixed", "Ungraded")
  end

  it "renders near-duplicate pairs with their similarity", :aggregate_failures do
    expect(rendered.text).to include("Near-duplicates", "#6", "#7", "0.97")
  end

  it "renders diversity", :aggregate_failures do
    expect(rendered.text).to include("Diversity", "0.41")
  end

  it "renders realism with its least realistic samples", :aggregate_failures do
    expect(rendered.text).to include("Realism", "0.81", "0.55", "#8", "#9")
  end

  describe "coverage" do
    def coverage_text = rendered.css("section, div").map(&:text).join

    it "renders a Coverage section listing the uncovered hints", :aggregate_failures do
      expect(rendered.text).to include("Coverage", "non-English subjects")
      expect(rendered.text).to match(/uncovered/i)
    end

    it "renders the covered hint with its samples", :aggregate_failures do
      expect(rendered.text).to include("long threads", "#3", "#5")
    end

    it "escapes the hint text" do
      report["coverage"] = { "status" => "ok", "uncovered" => [ "<script>alert(1)</script>" ],
                             "hints" => [ { "hint" => "<script>alert(1)</script>", "covered" => false, "sample_ids" => [] } ] }

      expect(rendered.to_html).not_to include("<script>alert(1)</script>")
    end

    it "says every hint is covered when none is uncovered" do
      report["coverage"] = { "status" => "ok", "hints" => [ { "hint" => "spam", "covered" => true, "sample_ids" => [ 1 ] } ], "uncovered" => [] }

      expect(coverage_text).to match(/Coverage.*(all|every).*covered/im)
    end

    {
      "no_hints" => [ { "status" => "no_hints", "hints" => [], "uncovered" => [] }, "no hints" ],
      "too_large" => [ { "status" => "too_large", "hints" => [], "uncovered" => [] }, "too large" ],
      "unavailable" => [ { "status" => "unavailable", "error" => "RubyLLM::ServerError", "hints" => [], "uncovered" => [] }, "RubyLLM::ServerError" ]
    }.each do |status, (section, expected)|
      it "renders the #{status} state without listing hints", :aggregate_failures do
        report["coverage"] = section

        expect { rendered }.not_to raise_error
        expect(rendered.text.downcase).to include("coverage", expected.downcase)
      end
    end

    it "says the semantic checks were not run when the section is null (rake report)", :aggregate_failures do
      report["coverage"] = nil

      expect(rendered.text).to include("Coverage")
      expect(coverage_text).to match(/Coverage.*not run/im)
    end

    it "renders an older report without the section", :aggregate_failures do
      report.delete("coverage")

      expect { rendered }.not_to raise_error
      expect(rendered.text).to include("Coverage")
    end

    it "tolerates malformed entries", :aggregate_failures do
      report["coverage"] = { "status" => "ok", "hints" => [ "bare", nil, { "covered" => false } ], "uncovered" => "nope" }

      expect { rendered }.not_to raise_error
    end

    it "never renders raw sample input stored with the section", :aggregate_failures do
      report["coverage"] = report["coverage"].merge("samples" => [ { "input" => "SECRET-BODY-TEXT" } ], "input" => "SECRET-BODY-TEXT")
      report["coverage"]["hints"].first["input"] = "SECRET-BODY-TEXT"
      report["coverage"]["hints"].first["excerpt"] = "SECRET-BODY-TEXT"

      expect(rendered.to_html).not_to include("SECRET-BODY-TEXT")
    end
  end

  describe "agreement" do
    def agreement_text = rendered.css("section, div").map(&:text).join

    it "renders the agreement with its counts", :aggregate_failures do
      expect(rendered.text).to include("Agreement", "0.80", "4", "5")
      expect(agreement_text).to match(/Agreement.*(4 of 5|80%)/m)
    end

    it "mentions the tied pairs" do
      expect(agreement_text).to match(/Agreement.*1 tie/im)
    end

    it "renders a nil agreement as n/a without raising", :aggregate_failures do
      report["agreement"] = { "status" => "ok", "shared_variants" => 3, "pairs" => 0, "agreeing_pairs" => 0, "ties" => 3, "agreement" => nil }

      expect { rendered }.not_to raise_error
      expect(agreement_text).to match(/Agreement.*n\/a/m)
    end

    {
      "insufficient" => [ { "status" => "insufficient", "shared_variants" => 2, "pairs" => 0, "agreeing_pairs" => 0, "ties" => 0, "agreement" => nil },
                          "not enough" ],
      "not_applicable" => [ { "status" => "not_applicable" }, "not applicable" ],
      "no_production" => [ { "status" => "no_production" }, "no production" ]
    }.each do |status, (section, expected)|
      it "renders the #{status} state", :aggregate_failures do
        report["agreement"] = section

        expect { rendered }.not_to raise_error
        expect(rendered.text).to include("Agreement")
        expect(rendered.text.downcase).to include(expected)
      end
    end

    it "shows the shared variant count when insufficient" do
      report["agreement"] = { "status" => "insufficient", "shared_variants" => 2, "pairs" => 0, "agreeing_pairs" => 0, "ties" => 0, "agreement" => nil }

      expect(agreement_text).to match(/Agreement.*2 shared variants/m)
    end

    it "says not computed when the report predates the section", :aggregate_failures do
      report.delete("agreement")

      expect { rendered }.not_to raise_error
      expect(agreement_text).to match(/Agreement.*not computed/im)
    end

    it "tolerates a null or malformed section" do
      report["agreement"] = nil
      expect { rendered }.not_to raise_error
      report["agreement"] = "nope"
      expect { described_class.new(dataset:, state:, experiments_since:).then { |c| render_inline(c) } }.not_to raise_error
    end

    it "never renders raw sample input stored with the section" do
      report["agreement"] = report["agreement"].merge("input" => "SECRET-BODY-TEXT", "samples" => [ { "input" => "SECRET-BODY-TEXT" } ])

      expect(rendered.to_html).not_to include("SECRET-BODY-TEXT")
    end
  end

  it "says none when there are no near-duplicate pairs" do
    report["near_duplicates"] = { "status" => "ok", "pairs" => [] }

    expect(rendered.css("section, div").map(&:text).join).to match(/Near-duplicates.*none/m)
  end

  {
    "unavailable" => [ { "status" => "unavailable", "error" => "Faraday::ConnectionFailed" }, "Faraday::ConnectionFailed" ],
    "too_large" => [ { "status" => "too_large", "samples" => 501 }, "501" ],
    "no_production" => [ { "status" => "no_production", "mean" => nil, "min" => nil, "least_realistic" => [] }, "no production" ],
    "not_applicable" => [ { "status" => "not_applicable" }, "not applicable" ]
  }.each do |status, (section, expected)|
    context "when the semantic sections are #{status}" do
      let(:report) do
        super().merge("near_duplicates" => section, "diversity" => section, "realism" => section)
      end

      it "renders the state without raising", :aggregate_failures do
        expect { rendered }.not_to raise_error
        expect(rendered.text.downcase).to include(expected.downcase)
        expect(rendered.text).to include("Near-duplicates", "Diversity", "Realism")
      end
    end
  end

  context "with a version 1 report without semantic sections" do
    let(:report) { super().except("near_duplicates", "diversity", "realism", "coverage") }

    it "renders the other sections and says the semantic checks were not run", :aggregate_failures do
      expect(rendered.text).to include("Validity", "Duplicates", "Discrimination")
      expect(rendered.text).to match(/not run|not computed|not checked/i)
    end
  end

  context "with null semantic sections (semantic checks off)" do
    let(:report) { super().merge("near_duplicates" => nil, "diversity" => nil, "realism" => nil, "coverage" => nil) }

    it "renders without raising" do
      expect { rendered }.not_to raise_error
    end
  end

  context "when the semantic sections carry raw input text" do
    let(:report) do
      super().merge("near_duplicates" => { "status" => "ok", "pairs" => [ { "sample_ids" => [ 1, 2 ], "similarity" => 0.99, "input" => "SECRET-BODY-TEXT" } ] },
                    "realism" => { "status" => "ok", "mean" => 0.5, "min" => 0.1, "least_realistic" => [ 1 ], "inputs" => [ "SECRET-BODY-TEXT" ] })
    end

    it "never renders it" do
      expect(rendered.to_html).not_to include("SECRET-BODY-TEXT")
    end
  end

  context "when stale" do
    let(:state) { :stale }
    let(:experiments_since) { 2 }

    it "renders a stale marker" do
      expect(rendered.text).to include("Stale")
    end

    it "renders how many experiments ran since the report was computed" do
      expect(rendered.text).to include("2 experiments since computed")
    end
  end

  context "with exactly one experiment since" do
    let(:experiments_since) { 1 }

    it "uses the singular" do
      expect(rendered.text).to include("1 experiment since computed")
    end
  end

  context "without experiments since" do
    it "omits the experiments line" do
      expect(rendered.text).not_to include("since computed")
    end
  end

  context "when never computed" do
    let(:state) { :not_computed }
    let(:dataset) { build_stubbed(:evaluation_dataset, id: 42, name: "Gate", quality_report: nil, quality_computed_at: nil) }

    it "says Not computed", :aggregate_failures do
      expect(rendered.text).to include("Not computed")
      expect(rendered.text).not_to include("Validity")
    end

    it "still offers Recompute" do
      expect(rendered.css("form[action='/evaluation/datasets/42/quality']")).not_to be_empty
    end
  end

  context "with a report from an older shape (missing sections, no version)" do
    let(:report) { { "sample_count" => 2 } }

    it "renders without raising and still offers Recompute", :aggregate_failures do
      expect { rendered }.not_to raise_error
      expect(rendered.css("form[action='/evaluation/datasets/42/quality']")).not_to be_empty
    end
  end

  context "with unchecked validity and insufficient discrimination" do
    let(:report) do
      { "version" => 1, "sample_count" => 2,
        "validity" => { "status" => "no_agent", "valid" => nil, "total" => 2, "invalid" => [] },
        "duplicates" => { "exact" => [], "conflicting" => [], "cross_dataset" => nil },
        "discrimination" => { "status" => "insufficient", "experiments" => 1, "variants" => 1,
                              "labels" => { "always_pass" => [], "always_fail" => [], "mixed" => [], "ungraded" => [ 1, 2 ] },
                              "inconsistent" => [] } }
    end

    it "renders the statuses", :aggregate_failures do
      expect(rendered.text).to include("no_agent").or include("not checked").or include("No agent")
      expect(rendered.text).to match(/insufficient/i)
    end
  end

  context "when the stored JSON carries raw input text" do
    let(:report) do
      super().merge("samples" => [ { "input" => { "email" => "SECRET-BODY-TEXT" } } ], "input" => "SECRET-BODY-TEXT")
    end

    it "never renders it" do
      expect(rendered.to_html).not_to include("SECRET-BODY-TEXT")
    end
  end
end

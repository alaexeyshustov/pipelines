require "rails_helper"

RSpec.describe Evaluation::DatasetListComponent, type: :component do
  subject(:rendered) { render_inline(described_class.new(rows: rows)) }

  def row(dataset, state, sample_count: 3)
    Evaluation::DatasetIndexQuery::Row.new(dataset: dataset, sample_count: sample_count, quality_state: state)
  end

  let(:computed_at) { Time.zone.local(2026, 12, 29, 10, 30) }
  let(:production) { build_stubbed(:evaluation_dataset, name: "Prod", agent_name: "Emails::ClassifyAgent", source: "db") }
  let(:gate) do
    build_stubbed(:evaluation_dataset, name: "Gate", agent_name: "Emails::ClassifyAgent", source: "file",
                                       quality_report: { "version" => 1 }, quality_computed_at: computed_at)
  end
  let(:rows) { [ row(production, :not_computed, sample_count: 7), row(gate, :fresh) ] }

  it "renders name, agent, source and active sample count", :aggregate_failures do
    expect(rendered.text).to include("Prod", "Gate", "Emails::ClassifyAgent", "db", "file")
    expect(rendered.css("tr", text: "Prod").text).to include("7")
  end

  it "links each dataset name to its page" do
    expect(rendered.css("a[href='/evaluation/datasets/#{production.id}']").map { |a| a.text.strip }).to include("Prod")
  end

  it "says 'Not computed' for a dataset without a report" do
    expect(rendered.css("tr", text: "Prod").text).to include("Not computed")
  end

  it "shows the computed time for a fresh report", :aggregate_failures do
    text = rendered.css("tr", text: "Gate").text
    expect(text).to include("2026-12-29")
    expect(text).not_to include("Stale")
  end

  context "with a stale report" do
    let(:rows) { [ row(gate, :stale) ] }

    it "marks it Stale and still shows the computed time", :aggregate_failures do
      expect(rendered.text).to include("Stale", "2026-12-29")
    end
  end

  context "without datasets" do
    let(:rows) { [] }

    it "renders an empty message" do
      expect(rendered.text).to include("No datasets")
    end
  end
end

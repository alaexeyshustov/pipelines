require "rails_helper"

RSpec.describe Evaluation::PromptListComponent, type: :component do
  subject(:rendered) { render_inline(described_class.new(prompts: prompts, scores: scores)) }

  let(:scores) { {} }
  let(:snapshot) { create(:orchestration_prompt, :snapshot, :active, name: "AgentA", version: 1) }
  let(:fork) { create(:orchestration_prompt, :fork, name: "AgentA", version: 2, source_prompt: snapshot) }
  let(:experiment) { create(:evaluation_experiment, prompt: snapshot, status: :completed) }
  let(:improved) { create(:orchestration_prompt, :improver, name: "AgentA", version: 3, source_experiment: experiment) }
  let(:legacy) { create(:orchestration_prompt, name: "AgentB", version: 1) }
  let(:prompts) { [ improved, fork, snapshot, legacy ] }

  def row_for(prompt)
    rendered.css("tr").find do |tr|
      tr.text.include?(prompt.name) && tr.css("td").any? { |td| td.text.strip == "v#{prompt.version}" }
    end
  end

  context "with prompts" do
    let(:scores) { { snapshot.id => Evaluation::PromptScoreQuery::Score.new(experiment_id: experiment.id, score: 0.756) } }

    it "shows the Active badge on the active row only" do
      expect(rendered.css("span").count { |s| s.text.strip == "Active" }).to eq(1)
      expect(row_for(snapshot).text).to include("Active")
      expect(row_for(fork).css("span").map { |s| s.text.strip }).not_to include("Active")
    end

    it "labels each origin" do
      expect(row_for(snapshot).text).to include("Snapshot")
      expect(row_for(fork).text).to include("Fork of v1")
      expect(row_for(improved).text).to include("Improved from experiment ##{experiment.id}")
    end

    it "links an improver origin to its experiment" do
      link = row_for(improved).css("a").find { |a| a.text.include?("experiment") }
      expect(link["href"]).to eq("/evaluation/experiments/#{experiment.id}")
    end

    it "shows a dash for a legacy version without origin" do
      expect(row_for(legacy).text).to include("—")
    end

    it "falls back to a plain Fork label when the source version is missing" do
      orphan = create(:orchestration_prompt, :fork, name: "AgentA", version: 9, source_prompt: nil)
      cell = render_inline(described_class.new(prompts: [ orphan ], scores: {})).text
      expect(cell).to include("Fork")
      expect(cell).not_to include("Fork of")
    end

    it "links a score to its experiment, formatted as a percentage" do
      link = row_for(snapshot).css("a").find { |a| a.text.include?("75.6%") }
      expect(link["href"]).to eq("/evaluation/experiments/#{experiment.id}")
    end

    it "shows a dash for a version without a score" do
      expect(row_for(fork).text).not_to match(/\d%/)
      expect(row_for(fork).text).to include("—")
    end

    it "falls back to a plain Improved label without a link when the source experiment is missing" do
      orphan = create(:orchestration_prompt, name: "AgentC", version: 4, metadata: { origin: { kind: "improver" } }.to_json)
      row = render_inline(described_class.new(prompts: [ orphan ], scores: {})).css("tr").find { |tr| tr.text.include?("AgentC") }
      expect(row.text).to include("Improved")
      expect(row.text).not_to include("from experiment")
      expect(row.css("a").map { |a| a.text.strip }).not_to include(a_string_matching(/Improved/))
    end

    it "shows a dash for a completed experiment without a gradeable score" do
      nil_scores = { fork.id => Evaluation::PromptScoreQuery::Score.new(experiment_id: experiment.id, score: nil) }
      row = render_inline(described_class.new(prompts: [ fork ], scores: nil_scores)).css("tr").find { |tr| tr.text.include?("AgentA") }
      expect(row.text).not_to match(/\d%/)
      expect(row.css("a").pluck("href")).not_to include("/evaluation/experiments/#{experiment.id}")
    end

    it "shows each hint", :aggregate_failures do
      text = rendered.text
      expect(text).to include("is the version pipelines run with")
      expect(text).to include("weighted overall grade of the version's latest completed experiment")
      expect(text).to include("newest other version")
      expect(text).to include("compares two selected versions")
      expect(text).to include("Improve Prompt")
    end

    it "keeps the Compare button and per-row actions" do
      expect(rendered.text).to include("Compare Experiments")
      expect(rendered.css("a, button").map { |n| n.text.strip }).to include("Diff", "Activate", "Deactivate")
    end
  end

  context "without prompts" do
    let(:prompts) { [] }

    it "explains how to create the first version, linking to the wizard" do
      expect(rendered.text).to include("No prompt versions yet")
      expect(rendered.css("a").pluck("href")).to include("/evaluation/experiments/new?step=1")
    end

    it "shows neither the table, the hints nor the Compare button" do
      expect(rendered.css("table")).to be_empty
      expect(rendered.text).not_to include("Compare Experiments")
      expect(rendered.text).not_to include("weighted overall grade")
    end
  end
end

require "rails_helper"

RSpec.describe Evaluation::ExperimentDetailComponent, type: :component do
  subject(:rendered) { render_inline(component) }

  def component(**options)
    metrics = Evaluation::Metric.for_agent(experiment.agent_name).order(:name).to_a
    described_class.new(experiment: experiment, metrics: metrics, sample_count: experiment.samples.count, **options)
  end

  let(:experiment) { create(:evaluation_experiment) }

  it "renders the records evaluated count" do
    expect(rendered.text).to include("Records evaluated")
  end

  it "renders the Metrics section heading" do
    expect(rendered.text).to include("Metrics")
  end

  context "when metrics exist for the agent" do
    before { create(:evaluation_metric, agent_name: experiment.prompt.name, name: "Precision") }

    it "renders the metric name" do
      expect(rendered.text).to include("Precision")
    end
  end

  context "when the experiment has a dataset" do
    let(:dataset) { create(:evaluation_dataset, name: "Gate cases") }
    let(:experiment) { create(:evaluation_experiment, dataset: dataset) }

    it "links the dataset name to its page" do
      link = rendered.css("a[href='/evaluation/datasets/#{dataset.id}']")
      expect(link.map { |a| a.text.strip }).to include("Gate cases")
    end
  end

  context "when the experiment recorded dataset samples" do
    let(:dataset) { create(:evaluation_dataset) }
    let(:recorded) do
      create(:evaluation_dataset_sample, dataset: dataset, input: { "email" => "subject: Job offer from ACME" })
    end
    let(:experiment) { create(:evaluation_experiment, dataset: dataset, dataset_sample_ids: [ recorded.id ]) }

    it "renders the Dataset Records section" do
      expect(rendered.text).to include("Dataset Records")
    end

    it "renders the record input data" do
      expect(rendered.text).to include("Job offer from ACME")
    end

    it "still shows a recorded sample that was retired afterwards" do
      recorded.update!(retired_at: Time.current)

      expect(rendered.text).to include("Job offer from ACME")
    end

    it "does not show samples added to the dataset after the run" do
      create(:evaluation_dataset_sample, dataset: experiment.dataset, input: { "email" => "subject: Added later" })

      expect(rendered.text).not_to include("Added later")
      expect(rendered.text).to include("1 record")
    end

    it "does not show an active sample that was not part of the run" do
      recorded.update!(retired_at: Time.current)
      create(:evaluation_dataset_sample, dataset: experiment.dataset, input: { "email" => "subject: Active but unrecorded" })

      expect(rendered.text).not_to include("Active but unrecorded")
    end
  end

  context "when dataset has no samples" do
    it "does not render the Dataset Records section" do
      expect(rendered.text).not_to include("Dataset Records")
    end
  end

  context "when the prompt has system and user prompts" do
    let(:experiment) do
      create(:evaluation_experiment, prompt: create(:orchestration_prompt, system_prompt: "You are an assistant", user_prompt: "Classify this email"))
    end

    it "renders a collapsible Prompt section" do
      expect(rendered.css("details summary").map(&:text)).to include(match(/Prompt/))
    end

    it "renders the system prompt text" do
      expect(rendered.text).to include("You are an assistant")
    end
  end

  context "when the prompt has an output schema" do
    let(:experiment) do
      create(:evaluation_experiment, prompt: create(:orchestration_prompt, output_schema: { "type" => "object", "properties" => { "label" => { "type" => "string" } } }))
    end

    it "renders a collapsible Output Schema section" do
      expect(rendered.css("details summary").map(&:text)).to include(match(/Output Schema/))
    end

    it "renders the schema as pretty JSON" do
      expect(rendered.text).to include('"type": "object"')
    end
  end

  context "when the prompt has no output schema" do
    it "does not render the Output Schema section" do
      expect(rendered.text).not_to include("Output Schema")
    end
  end

  context "when a newer experiment exists" do
    before do
      create(:evaluation_experiment, status: :pending, prompt: experiment.prompt)
    end

    it "shows the pending notification" do
      expect(rendered.text).to include("pending")
    end
  end

  describe "header actions" do
    let(:experiment) { create(:evaluation_experiment, status: :completed) }
    let(:labels) { rendered.css("a, button").map { |n| n.text.strip } }

    it "offers Improve Prompt and Activate for a completed experiment with an inactive prompt" do
      expect(labels).to include("Improve Prompt", "Activate")
    end

    it "does not offer Activate once the prompt is active" do
      experiment.prompt.activate!
      expect(labels).not_to include("Activate")
    end

    it "does not offer Activate for an experiment that is not completed" do
      experiment.update!(status: :pending)
      expect(labels).not_to include("Activate")
    end

    context "when a newer completed experiment exists" do
      before { create(:evaluation_experiment, status: :completed, prompt: experiment.prompt) }

      it "offers View Comparison instead of Improve Prompt" do
        expect(labels).to include("View Comparison")
        expect(labels).not_to include("Improve Prompt")
      end
    end

    context "when the newer experiment is not completed" do
      before { create(:evaluation_experiment, status: :pending, prompt: experiment.prompt) }

      it "offers neither Improve Prompt nor View Comparison" do
        expect(labels).not_to include("View Comparison", "Improve Prompt")
      end
    end
  end

  describe "a metric whose results all have a nil score" do
    let(:experiment) { create(:evaluation_experiment, status: :completed) }

    before do
      create(:evaluation_metric, agent_name: experiment.prompt.name, name: "precision", weight: 1.0)
      create_graded_result(experiment: experiment, metric_name: "precision", score: nil)
    end

    it "renders without error and shows no weighted grade value" do
      expect { render_inline(component) }.not_to raise_error
      expect(component.overall_avg).to be_nil
    end
  end

  describe "#overall_avg with an inactive metric" do
    let(:experiment) { create(:evaluation_experiment, status: :completed) }

    before do
      agent = experiment.prompt.name
      create(:evaluation_metric, agent_name: agent, name: "precision", weight: 3.0)
      create(:evaluation_metric, agent_name: agent, name: "legacy", weight: 1.0, active: false)
      create_graded_result(experiment: experiment, metric_name: "precision", score: 1.0)
      create_graded_result(experiment: experiment, metric_name: "legacy", score: 0.0)
    end

    it "weights the inactive metric in like any other" do
      expect(component.overall_avg).to be_within(1e-9).of(0.75)
    end
  end

  describe "scores and usage" do
    subject(:rendered) { render_inline(component(usage: usage, pass_rate: 0.75, metric_pass_rates: { "precision" => 0.5 })) }

    let(:experiment) { create(:evaluation_experiment, status: :completed) }
    let(:usage) { nil }

    before do
      create(:evaluation_metric, agent_name: experiment.prompt.name, name: "precision", weight: 3.0)
      create(:evaluation_metric, agent_name: experiment.prompt.name, name: "recall", weight: 1.0)
      allow(experiment).to receive(:per_metric_averages).and_return({ "precision" => 0.8, "recall" => 0.4 })
    end

    it "shows metric averages as percentages with their pass rate" do
      expect(rendered.text).to include("80%", "40%", "50% pass")
    end

    it "shows the weighted grade and the overall pass rate" do
      expect(rendered.text).to include("Weighted grade", "70.0%", "75.0%")
    end

    it "does not render a cost block without usage" do
      expect(rendered.text).not_to include("Cost")
    end

    context "with usage" do
      let(:usage) do
        Evaluation::ExperimentUsageQuery::Usage.new(
          input_tokens: 12_000, output_tokens: 3_400, total_tokens: 15_400, cache_read_tokens: 0,
          cost: BigDecimal("0.0421"), judge_cost: BigDecimal("0.0123"), calls: 7, models: { "gpt-5.4" => 6, "jev-latest" => 1 }
        )
      end

      it "shows cost, tokens and models used" do
        expect(rendered.text).to include("$0.0421", "12,000 in / 3,400 out", "gpt-5.4, jev-latest")
      end
    end

    context "with usage that has judge cost" do
      let(:usage) do
        Evaluation::ExperimentUsageQuery::Usage.new(
          input_tokens: 12_000, output_tokens: 3_400, total_tokens: 15_400, cache_read_tokens: 0,
          cost: BigDecimal("0.0421"), judge_cost: BigDecimal("0.0123"), calls: 7, models: { "gpt-5.4" => 7 }
        )
      end

      it "labels the all-usage cost as the total including the judge and shows the judge cost" do
        expect(row_value("Total LLM cost (incl. judge)")).to eq("$0.0421")
        expect(row_value("Judge cost")).to eq("$0.0123")
        expect(rendered.css("dt").map { |dt| dt.text.strip }).not_to include("Cost")
      end
    end

    context "when running" do
      let(:experiment) { create(:evaluation_experiment, status: :running, pending_samples_count: 3) }

      it "shows progress" do
        expect(rendered.text).to include("3 pending")
      end
    end
  end

  describe "measurements" do
    subject(:rendered) { render_inline(component(measurements: measurements)) }

    let(:experiment) { create(:evaluation_experiment, status: :completed) }
    let(:measured) do
      { p50_ms: 850, p95_ms: 2400, total_cost: BigDecimal("0.04"), mean_cost: BigDecimal("0.02"),
        measured_count: 2, cost_partial: false }
    end
    let(:measurements) { Data.define(*measured.keys).new(**measured) }

    it "shows latency p50 / p95 formatted as durations" do
      expect(row_value("Latency p50 / p95")).to eq("850 ms / 2.4 s")
    end

    it "shows the agent cost total and mean per sample" do
      expect(row_value("Agent cost")).to include("$0.0400", "$0.0200")
      expect(row_value("Agent cost")).not_to include("partial")
    end

    context "when no sample is priced" do
      let(:measured) { super().merge(total_cost: nil, mean_cost: nil, cost_partial: true) }

      it "shows an em dash for the cost" do
        expect(row_value("Agent cost")).to include("—")
      end
    end

    context "when some samples are unpriced" do
      let(:measured) { super().merge(cost_partial: true) }

      it "marks the agent cost as partial" do
        expect(row_value("Agent cost")).to include("$0.0400", "partial")
      end
    end

    context "when nothing was measured" do
      let(:measured) do
        { p50_ms: nil, p95_ms: nil, total_cost: nil, mean_cost: nil, measured_count: 0, cost_partial: false }
      end

      it "renders no measurement rows" do
        expect(rendered.text).not_to include("Latency p50 / p95")
        expect(rendered.text).not_to include("Agent cost")
      end
    end

    context "without the measurements argument" do
      subject(:rendered) { render_inline(component) }

      it "renders no measurement rows" do
        expect(rendered.text).not_to include("Latency p50 / p95")
        expect(rendered.text).not_to include("Agent cost")
      end
    end
  end

  def row_value(label)
    rendered.css("dt").find { |dt| dt.text.strip == label }&.next_element&.text&.squish
  end
end

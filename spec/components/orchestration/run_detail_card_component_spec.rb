require "rails_helper"

RSpec.describe Orchestration::RunDetailCardComponent, type: :component do
  subject(:rendered) { render_inline(component) }

  let(:run) do
    build_stubbed(:orchestration_pipeline_run,
                  triggered_by: "manual",
                  started_at: Time.zone.parse("2026-04-08 10:00:00"),
                  finished_at: Time.zone.parse("2026-04-08 10:01:00"),
                  initial_input: nil,
                  error: nil)
  end
  let(:component) { described_class.new(run: run) }

  it "renders the detail card wrapper" do
    expect(rendered.css("[data-testid='run-detail-card']")).to be_present
  end

  it "renders triggered_by" do
    expect(rendered.css("dd").first.text.strip).to eq("manual")
  end

  it "renders formatted started_at" do
    expect(rendered.text).to include("2026-04-08 10:00:00")
  end

  it "renders formatted finished_at" do
    expect(rendered.text).to include("2026-04-08 10:01:00")
  end

  it "renders duration" do
    expect(rendered.text).to include("1 minute")
  end

  it "does not render an initial input section when absent" do
    expect(rendered.css("details")).to be_empty
  end

  it "does not render an error banner when absent" do
    expect(rendered.css("[data-testid='run-error']")).to be_empty
  end

  context "when triggered_by is nil" do
    let(:run) do
      build_stubbed(:orchestration_pipeline_run,
                    triggered_by: nil, started_at: nil, finished_at: nil,
                    initial_input: nil, error: nil)
    end

    it "renders an em-dash for triggered_by" do
      expect(rendered.css("dd").first.text.strip).to eq("—")
    end
  end

  context "when started_at is nil" do
    let(:run) do
      build_stubbed(:orchestration_pipeline_run,
                    started_at: nil, finished_at: nil,
                    initial_input: nil, error: nil)
    end

    it "renders em-dash for started" do
      expect(rendered.css("dd")[1].text.strip).to eq("—")
    end
  end

  context "when finished_at is nil" do
    let(:run) do
      build_stubbed(:orchestration_pipeline_run,
                    started_at: Time.zone.parse("2026-04-08 10:00:00"),
                    finished_at: nil, initial_input: nil, error: nil)
    end

    it "renders em-dash for finished" do
      expect(rendered.css("dd")[2].text.strip).to eq("—")
    end

    it "renders em-dash for duration" do
      expect(rendered.css("dd")[3].text.strip).to eq("—")
    end
  end

  context "when initial_input is present" do
    let(:run) do
      build_stubbed(:orchestration_pipeline_run,
                    started_at: nil, finished_at: nil, error: nil,
                    initial_input: { "key" => "value" })
    end

    it "renders a details/summary for initial input" do
      expect(rendered.css("details")).to be_present
      expect(rendered.css("details summary").text.strip).to eq("Initial Input")
    end

    it "renders the JSON content inside a pre tag" do
      expect(rendered.css("pre").text).to include('"key"')
    end
  end

  context "when error is present" do
    let(:run) do
      build_stubbed(:orchestration_pipeline_run,
                    started_at: nil, finished_at: nil, initial_input: nil,
                    error: "Something went wrong")
    end

    it "renders the error message" do
      expect(rendered.text).to include("Something went wrong")
    end

    it "renders the error inside the error banner" do
      expect(rendered.css("[data-testid='run-error']")).to be_present
    end
  end

  describe "#formatted_started_at" do
    it "returns formatted timestamp when present" do
      expect(component.formatted_started_at).to eq("2026-04-08 10:00:00")
    end

    context "when started_at is nil" do
      let(:run) { build_stubbed(:orchestration_pipeline_run, started_at: nil, finished_at: nil, initial_input: nil, error: nil) }

      it "returns em-dash" do
        expect(component.formatted_started_at).to eq("—")
      end
    end
  end

  describe "#formatted_finished_at" do
    it "returns formatted timestamp when present" do
      expect(component.formatted_finished_at).to eq("2026-04-08 10:01:00")
    end

    context "when finished_at is nil" do
      let(:run) { build_stubbed(:orchestration_pipeline_run, started_at: nil, finished_at: nil, initial_input: nil, error: nil) }

      it "returns em-dash" do
        expect(component.formatted_finished_at).to eq("—")
      end
    end
  end

  describe "#duration" do
    it "returns a human-readable duration when both timestamps present" do
      expect(component.duration).to eq("1 minute")
    end

    context "when started_at is nil" do
      let(:run) { build_stubbed(:orchestration_pipeline_run, started_at: nil, finished_at: nil, initial_input: nil, error: nil) }

      it "returns em-dash" do
        expect(component.duration).to eq("—")
      end
    end

    context "when finished_at is nil" do
      let(:run) do
        build_stubbed(:orchestration_pipeline_run,
                      started_at: Time.zone.parse("2026-04-08 10:00:00"),
                      finished_at: nil, initial_input: nil, error: nil)
      end

      it "returns em-dash" do
        expect(component.duration).to eq("—")
      end
    end
  end

  # GH #179
  context "when the run targets a step" do
    include Rails.application.routes.url_helpers

    let(:step) { build_stubbed(:orchestration_step, name: "Classify") }
    let(:source) { build_stubbed(:orchestration_pipeline_run, pipeline: run_pipeline) }
    let(:run_pipeline) { build_stubbed(:orchestration_pipeline) }
    let(:run) do
      build_stubbed(:orchestration_pipeline_run, pipeline: run_pipeline, target_step: step, source_run: source,
                                                 started_at: nil, finished_at: nil, initial_input: nil, error: nil)
    end

    it "shows the target step" do
      expect(rendered.css("[data-testid='run-detail-card']").text).to include("Classify")
    end

    it "links to the source run" do
      expect(rendered.css("a[href='#{orchestration_pipeline_pipeline_run_path(run_pipeline, source)}']")).to be_present
    end
  end

  context "when the run is a full run" do
    it "shows no target step or source link", :aggregate_failures do
      expect(rendered.text).not_to include("Source run")
      expect(rendered.css("a")).to be_empty
    end
  end

  # GH #269: the cost of the run, from Orchestration::PipelineRunUsageQuery (the controller queries; the component does not)
  describe "usage" do
    subject(:rendered) { render_inline(described_class.new(run:, usage:)) }

    let(:run) { create(:orchestration_pipeline_run, status: "completed", initial_input: nil, error: nil) }
    let(:usage) { Orchestration::PipelineRunUsageQuery.call(run_ids: [ run.id ]).by_run[run.id] }

    def add_usage(**attrs)
      RubyLLM::ActiveRecord::Usage.create!(
        { operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded", input_tokens: 1200, output_tokens: 300,
          total_cost: 0.0123, workflow_id: "pipeline-run-#{run.id}" }.merge(attrs)
      )
    end

    context "when the run has usage" do
      before do
        add_usage
        add_usage(input_tokens: 800, output_tokens: 200, total_cost: 0.01)
      end

      it "shows the run's total cost", :aggregate_failures do
        expect(rendered.css("[data-testid='run-cost']").text).to include("$0.0223")
        expect(rendered.css("[data-testid='run-cost']").text).not_to include("—")
      end

      it "shows the input and output tokens", :aggregate_failures do
        tokens = rendered.css("[data-testid='run-tokens']").text

        expect(tokens).to include("2,000")
        expect(tokens).to include("500")
      end

      it "formats the tokens as 'in / out'" do
        expect(rendered.css("[data-testid='run-tokens']").text.strip).to eq("2,000 in / 500 out")
      end
    end

    context "when the run has no usage" do
      it "shows a placeholder instead of a cost", :aggregate_failures do
        expect(rendered.css("[data-testid='run-cost']").text.strip).to eq("—")
        expect(rendered.text).not_to include("$0.0000")
      end

      it "shows a placeholder instead of the tokens", :aggregate_failures do
        expect(rendered.css("[data-testid='run-tokens']").text.strip).to eq("—")
        expect(rendered.css("[data-testid='run-tokens']").text).not_to include("0 in")
      end
    end

    context "when the usage is the empty usage" do
      let(:usage) { Orchestration::PipelineRunUsageQuery::EMPTY }

      it "shows the placeholder" do
        expect(rendered.css("[data-testid='run-cost']").text.strip).to eq("—")
      end

      it "shows the placeholder for the tokens" do
        expect(rendered.css("[data-testid='run-tokens']").text.strip).to eq("—")
      end
    end
  end
end

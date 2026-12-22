require "rails_helper"

RSpec.describe Orchestration::UsageWorkflow do
  let(:pipeline) { create(:orchestration_pipeline, name: "Inbox") }
  let(:step)     { create(:orchestration_step, pipeline:, name: "classify", position: 1) }
  let(:run)      { create(:orchestration_pipeline_run, pipeline:, status: "pending") }

  def stub_openai
    stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: { id: "c", object: "chat.completion", model: "gpt-4o-mini",
              choices: [ { index: 0, message: { role: "assistant", content: "hi" }, finish_reason: "stop" } ],
              usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }.to_json
    )
  end

  def ask
    RubyLLM.chat(model: "gpt-4o-mini", provider: :openai, assume_model_exists: true).ask("hello")
  end

  def usages = RubyLLM::ActiveRecord::Usage.order(:id)

  describe ".run_id" do
    it "is pipeline-run-<id>" do
      expect(described_class.run_id(run)).to eq("pipeline-run-#{run.id}")
    end
  end

  describe ".step_id" do
    it "is step-<id>" do
      expect(described_class.step_id(step)).to eq("step-#{step.id}")
    end
  end

  describe ".run_id_for / .step_id_for" do
    it "build the ids from bare ids", :aggregate_failures do
      expect(described_class.run_id_for(7)).to eq("pipeline-run-7")
      expect(described_class.step_id_for(9)).to eq("step-9")
    end
  end

  describe ".run" do
    it "returns the block value" do
      expect(described_class.run(run) { :value }).to eq(:value)
    end

    it "names the workflow after the pipeline and gives it the run id", :aggregate_failures do
      stub_openai

      described_class.run(run) { ask }

      expect(usages.last).to have_attributes(workflow_id: "pipeline-run-#{run.id}", workflow_name: "Pipeline Inbox",
                                             workflow_step_id: nil)
    end

    it "lets Busy and Superseded escape unchanged", :aggregate_failures do
      [ Orchestration::PipelineRunner::Busy, Orchestration::PipelineRunner::Superseded ].each do |error|
        expect { described_class.run(run) { raise error, "same" } }.to raise_error(error, "same")
      end
    end
  end

  describe ".step" do
    context "when called outside a run" do
      it "yields without a workflow, returns the block value and writes no step-stamped rows", :aggregate_failures do
        stub_openai

        value = described_class.step(step) { ask && :value }

        expect(value).to eq(:value)
        expect(usages.last).to have_attributes(workflow_id: nil, workflow_step_id: nil)
      end
    end

    it "returns the block value" do
      expect(described_class.run(run) { described_class.step(step) { :value } }).to eq(:value)
    end

    it "stamps rows with the workflow and the step id and name" do
      stub_openai

      described_class.run(run) { described_class.step(step) { ask } }

      expect(usages.last).to have_attributes(workflow_id: "pipeline-run-#{run.id}", workflow_step_id: "step-#{step.id}",
                                             workflow_step_name: "classify")
    end

    it "reaches rows written in parallel Async::Helpers.with_semaphore children", :aggregate_failures do
      stub_openai

      described_class.run(run) do
        described_class.step(step) { Async::Helpers.with_semaphore(concurrency: 2, items: [ 1, 2 ]) { ask } }
      end

      expect(usages.count).to eq(2)
      expect(usages.pluck(:workflow_id, :workflow_step_id)).to all(eq([ "pipeline-run-#{run.id}", "step-#{step.id}" ]))
    end

    it "reaches rows written in a nested semaphore inside a parallel child", :aggregate_failures do
      stub_openai

      described_class.run(run) do
        described_class.step(step) do
          Async::Helpers.with_semaphore(concurrency: 2, items: [ 1, 2 ]) do
            Async::Helpers.with_semaphore(concurrency: 2, items: [ 1, 2 ]) { ask }
          end
        end
      end

      expect(usages.count).to eq(4)
      expect(usages.pluck(:workflow_step_id)).to all(eq("step-#{step.id}"))
    end

    it "keeps the steps of one run apart", :aggregate_failures do
      stub_openai
      other = create(:orchestration_step, pipeline:, name: "extract", position: 2)

      described_class.run(run) do
        described_class.step(step) { ask }
        described_class.step(other) { ask }
      end

      expect(usages.pluck(:workflow_step_id)).to eq([ "step-#{step.id}", "step-#{other.id}" ])
    end
  end

  describe "the fiber value" do
    def current = Fiber[described_class::FIBER_KEY]

    it "is set inside a run and cleared after it", :aggregate_failures do
      inside = nil

      described_class.run(run) { inside = current }

      expect(inside).to be_a(RubyLLM::Workflow)
      expect(current).to be_nil
    end

    it "is cleared after a run that raises", :aggregate_failures do
      expect { described_class.run(run) { raise "boom" } }.to raise_error("boom")

      expect(current).to be_nil
    end

    it "restores the outer run's workflow after a nested run", :aggregate_failures do
      other = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      seen = []

      described_class.run(run) do
        seen << current
        described_class.run(other) { seen << current }
        seen << current
      end

      expect(seen[1]).not_to equal(seen[0])
      expect(seen[2]).to equal(seen[0])
    end

    it "restores the outer run's workflow after a failing nested run" do
      other = create(:orchestration_pipeline_run, pipeline:, status: "pending")
      seen = []

      described_class.run(run) do
        seen << current
        expect { described_class.run(other) { raise "boom" } }.to raise_error("boom")
        seen << current
      end

      expect(seen.last).to equal(seen.first)
    end
  end
end

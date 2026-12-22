require "rails_helper"

# GH #269: ruby_llm-monitoring records every /ruby_llm/ notification. The workflow events that
# Orchestration::UsageWorkflow emits (workflow.ruby_llm, workflow_step.ruby_llm) are bookkeeping, not
# LLM requests, and a failing step would put its exception message on the dashboard.
RSpec.describe "RubyLLM monitoring of workflow events", type: :request do
  let(:pipeline) { create(:orchestration_pipeline) }
  let(:step)     { create(:orchestration_step, pipeline:, name: "classify", position: 1) }
  let(:run)      { create(:orchestration_pipeline_run, pipeline:, status: "running") }

  it "records no event for a workflow and its steps" do
    expect {
      Orchestration::UsageWorkflow.run(run) { Orchestration::UsageWorkflow.step(step) { :done } }
    }.not_to change(RubyLLM::Monitoring::Event, :count)
  end

  it "records no event, and no exception message, when a step raises", :aggregate_failures do
    expect {
      expect {
        Orchestration::UsageWorkflow.run(run) { Orchestration::UsageWorkflow.step(step) { raise "secret step failure" } }
      }.to raise_error(RuntimeError, "secret step failure")
    }.not_to change(RubyLLM::Monitoring::Event, :count)
    expect(RubyLLM::Monitoring::Event.where("payload LIKE ?", "%secret step failure%")).to be_empty
  end

  it "still records a regular LLM request" do
    stub_request(:post, "https://api.mistral.ai/v1/chat/completions").to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: { id: "cmpl-test", object: "chat.completion", model: "mistral-large-latest",
              choices: [ { index: 0, message: { role: "assistant", content: "hi" }, finish_reason: "stop" } ],
              usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }.to_json
    )

    expect {
      RubyLLM.chat(model: "mistral-large-latest", provider: :mistral).ask("hello")
    }.to change(RubyLLM::Monitoring::Event, :count).by_at_least(1)
  end

  # A dev reload re-runs the initializer's config.to_prepare block; its changes must be idempotent.
  describe "the initializer, re-run on reload" do
    let(:subscriber) { RubyLLM::Monitoring::EventSubscriber }
    let(:controller) { RubyLLM::Monitoring::ApplicationController }

    # Modules prepended onto the subscriber that override #call from this initializer (or the file it moved to,
    # Telemetry::SkipWorkflowEvents in lib/telemetry/skip_workflow_events.rb).
    def skip_modules
      subscriber.ancestors.take_while { |mod| mod != subscriber }.select do |mod|
        mod.instance_method(:call).source_location&.first.to_s.match?(/ruby_llm_monitoring|skip_workflow_events/)
      end
    end

    def prepare!
      Rails.application.reloader.prepare!
    end

    it "prepends the workflow-event skip once, however often to_prepare runs", :aggregate_failures do
      2.times { prepare! }

      expect(skip_modules.size).to eq(1)
    end

    it "keeps the other to_prepare changes idempotent", :aggregate_failures do
      2.times { prepare! }

      expect(controller.ancestors.count(Authentication)).to eq(1)
      expect(subscriber::FILTERED_PAYLOAD_KEYS).to include(:report, :trial)
      expect(subscriber::FILTERED_PAYLOAD_KEYS.tally.values.uniq).to eq([ 1 ])
    end

    it "registers the /monitoring CSP block once" do
      prepare!
      callbacks = controller._process_action_callbacks.to_a.size

      prepare!

      expect(controller._process_action_callbacks.to_a.size).to eq(callbacks)
    end
  end
end

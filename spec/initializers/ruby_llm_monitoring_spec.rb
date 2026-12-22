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
end

require "rails_helper"

RSpec.describe Orchestration::ActionRunRepository do
  include ActiveSupport::Testing::TimeHelpers

  let(:pipeline_run) { create(:orchestration_pipeline_run) }
  let(:action_run) { create(:orchestration_action_run, pipeline_run:, status: "pending") }
  let(:now) { Time.zone.local(2026, 4, 1, 12) }

  before { travel_to now }

  it ".create_pending creates a pending run of the step action with an empty input" do
    step_action = create(:orchestration_step_action)
    created = described_class.create_pending(pipeline_run, step_action)
    expect(created.reload).to have_attributes(pipeline_run:, step_action:, status: "pending", input: {})
  end

  it ".reset puts a run back to pending and empty" do
    chat = create(:chat)
    action_run.update!(status: "failed", input: { "a" => 1 }, output: { "b" => 2 }, error: "boom",
                       error_details: { "category" => "x" }, chat:, agent_snapshot: { "model" => "m" },
                       started_at: now, finished_at: now)

    described_class.reset(action_run)

    expect(action_run.reload).to have_attributes(status: "pending", input: {}, output: nil, error: nil, error_details: nil,
                                                 chat_id: nil, agent_snapshot: nil, started_at: nil, finished_at: nil)
  end

  it ".reload_all returns fresh copies in the given order, with their step actions loaded" do
    first, second = create_list(:orchestration_action_run, 2, pipeline_run:)
    Orchestration::ActionRun.where(id: second.id).update_all(status: "completed")

    fresh = described_class.reload_all([ second, first ])

    expect(fresh.map(&:id)).to eq([ second.id, first.id ])
    expect(fresh.first.status).to eq("completed")
    expect(fresh).to all(satisfy { |run| run.association(:step_action).loaded? })
  end

  it ".assign_input stores the input" do
    described_class.assign_input(action_run, { "ids" => [ 1 ] })
    expect(action_run.reload.input).to eq("ids" => [ 1 ])
  end

  it ".mark_running sets the status and the start" do
    described_class.mark_running(action_run)
    expect(action_run.reload).to have_attributes(status: "running", started_at: now)
  end

  it ".mark_completed stores the output and clears an earlier error" do
    action_run.update!(error: "old", error_details: { "category" => "x" })
    described_class.mark_completed(action_run, { "result" => "ok" })
    expect(action_run.reload).to have_attributes(status: "completed", output: { "result" => "ok" }, error: nil,
                                                 error_details: nil, finished_at: now)
  end

  it ".mark_failed stores the error and its details" do
    described_class.mark_failed(action_run, "boom", details: { "category" => "provider" })
    expect(action_run.reload).to have_attributes(status: "failed", error: "boom", error_details: { "category" => "provider" },
                                                 finished_at: now)
  end

  it ".mark_failed stores no details by default" do
    described_class.mark_failed(action_run, "boom")
    expect(action_run.reload).to have_attributes(status: "failed", error: "boom", error_details: nil)
  end

  it ".record_agent stores the chat and the agent snapshot, leaving updated_at" do
    chat = create(:chat)
    updated_at = action_run.updated_at
    snapshot = { model: "gpt", prompt: "p", tools: [ "T" ], output_schema: nil }
    travel 1.minute

    described_class.record_agent(action_run, chat_id: chat.id, agent_snapshot: snapshot)

    expect(action_run.reload).to have_attributes(chat_id: chat.id, updated_at:,
                                                 agent_snapshot: { "model" => "gpt", "prompt" => "p", "tools" => [ "T" ], "output_schema" => nil })
  end
end

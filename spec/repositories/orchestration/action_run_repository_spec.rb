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

  # GH #179
  describe ".completed_outputs" do
    def action_run_for(run, output_key, status:, output:)
      create(:orchestration_action_run, pipeline_run: run, status:, output:,
                                        step_action: create(:orchestration_step_action, output_key:))
    end

    it "maps the output keys of the completed runs to their outputs" do
      action_run_for(pipeline_run, "a", status: "completed", output: { "x" => 1 })
      action_run_for(pipeline_run, "b", status: "completed", output: { "y" => 2 })

      expect(described_class.completed_outputs(pipeline_run)).to eq({ "a" => { "x" => 1 }, "b" => { "y" => 2 } })
    end

    it "leaves out runs that are not completed and runs of other pipeline runs" do
      action_run_for(pipeline_run, "failed_one", status: "failed", output: nil)
      action_run_for(pipeline_run, "pending_one", status: "pending", output: nil)
      action_run_for(create(:orchestration_pipeline_run), "other", status: "completed", output: { "z" => 3 })

      expect(described_class.completed_outputs(pipeline_run)).to eq({})
    end

    it "reads them in one query" do
      3.times { |i| action_run_for(pipeline_run, "k#{i}", status: "completed", output: { "i" => i }) }
      queries = []
      counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.completed_outputs(pipeline_run) }

      expect(queries.size).to eq(1)
    end
  end

  describe ".fail_active" do
    let(:other_run) { create(:orchestration_pipeline_run) }

    it "fails the pending and running action runs of the given runs, with the error and the finish time" do
      pending = create(:orchestration_action_run, pipeline_run:, status: "pending")
      running = create(:orchestration_action_run, pipeline_run:, status: "running")

      described_class.fail_active([ pipeline_run.id ], "boom", finished_at: now)

      expect(Orchestration::ActionRun.where(id: [ pending.id, running.id ])).to all(have_attributes(status: "failed", error: "boom", finished_at: now))
    end

    it "leaves completed and already failed action runs alone" do
      completed = create(:orchestration_action_run, pipeline_run:, status: "completed", output: { "a" => 1 })
      failed = create(:orchestration_action_run, pipeline_run:, status: "failed", error: "earlier")

      described_class.fail_active([ pipeline_run.id ], "boom")

      expect(completed.reload).to have_attributes(status: "completed", error: nil, output: { "a" => 1 })
      expect(failed.reload).to have_attributes(status: "failed", error: "earlier")
    end

    it "leaves the action runs of other pipeline runs alone" do
      foreign = create(:orchestration_action_run, pipeline_run: other_run, status: "running")
      create(:orchestration_action_run, pipeline_run:, status: "running")

      described_class.fail_active([ pipeline_run.id ], "boom")

      expect(foreign.reload.status).to eq("running")
    end

    it "returns the number of action runs it failed" do
      create(:orchestration_action_run, pipeline_run:, status: "running")
      create(:orchestration_action_run, pipeline_run: other_run, status: "pending")
      create(:orchestration_action_run, pipeline_run:, status: "completed")

      expect(described_class.fail_active([ pipeline_run.id, other_run.id ], "boom")).to eq(2)
    end

    it "finishes at the current time by default" do
      running = create(:orchestration_action_run, pipeline_run:, status: "running")

      described_class.fail_active([ pipeline_run.id ], "boom")

      expect(running.reload.finished_at).to eq(now)
    end
  end
end

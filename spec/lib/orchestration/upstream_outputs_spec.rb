require "rails_helper"

RSpec.describe "Orchestration::UpstreamOutputs" do
  let(:pipeline) { create(:orchestration_pipeline) }
  let(:step) { create(:orchestration_step, pipeline:, position: 1) }

  def step_action(output_key)
    (@step_actions ||= {})[output_key] ||= create(:orchestration_step_action, step:, output_key:)
  end

  def record(run, output_key, output, status: "completed")
    create(:orchestration_action_run, pipeline_run: run, step_action: step_action(output_key), status:, output:)
  end

  it "is empty without a source run" do
    expect(Orchestration::UpstreamOutputs.for(nil)).to eq({})
  end

  it "collects the completed outputs of the run" do
    run = create(:orchestration_pipeline_run, pipeline:, status: "completed")
    record(run, "a", { "x" => 1 })

    expect(Orchestration::UpstreamOutputs.for(run)).to eq({ "a" => { "x" => 1 } })
  end

  it "merges the source chain, and the newer run overrides the older one" do
    older = create(:orchestration_pipeline_run, pipeline:, status: "failed")
    record(older, "a", { "v" => "old" })
    record(older, "b", { "v" => "b" })
    newer = create(:orchestration_pipeline_run, pipeline:, status: "completed", target_step: step, source_run: older)
    record(newer, "a", { "v" => "new" })

    expect(Orchestration::UpstreamOutputs.for(newer)).to eq({ "a" => { "v" => "new" }, "b" => { "v" => "b" } })
  end

  it "leaves out failed and pending action runs" do
    run = create(:orchestration_pipeline_run, pipeline:, status: "failed")
    record(run, "done", { "ok" => true })
    record(run, "broken", nil, status: "failed")
    record(run, "waiting", nil, status: "pending")

    expect(Orchestration::UpstreamOutputs.for(run).keys).to eq([ "done" ])
  end

  it "does not let a failed rerun hide the output of the older completed one" do
    older = create(:orchestration_pipeline_run, pipeline:, status: "completed")
    record(older, "a", { "v" => "kept" })
    newer = create(:orchestration_pipeline_run, pipeline:, status: "failed", target_step: step, source_run: older)
    record(newer, "a", nil, status: "failed")

    expect(Orchestration::UpstreamOutputs.for(newer)).to eq({ "a" => { "v" => "kept" } })
  end
end

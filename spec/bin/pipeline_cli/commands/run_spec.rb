require "rails_helper"

load Rails.root.join("bin/pipeline").to_s unless defined?(PipelineCLI)

RSpec.describe PipelineCLI::Commands::Run do
  let(:schema) do
    { "type" => "object", "required" => %w[providers],
      "properties" => { "providers" => { "type" => "array", "items" => { "type" => "string", "enum" => %w[gmail yahoo] } } } }
  end
  let(:pipeline) { create(:orchestration_pipeline, name: "Ingest", initial_input_schema: schema) }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }

  def invoke(*arguments)
    Dry::CLI.new(PipelineCLI::Commands).call(arguments: [ "run", *arguments ], out:, err:)
  end

  def exit_status(*arguments)
    invoke(*arguments)
    0
  rescue SystemExit => e
    e.status
  end

  it "passes providers=gmail,yahoo as one value and stores it as an array" do
    expect(exit_status("--pipeline", pipeline.id.to_s, "providers=gmail,yahoo")).to eq(0)

    expect(Orchestration::PipelineRun.last.initial_input).to eq("providers" => %w[gmail yahoo])
    expect(PipelineRunJob).to have_been_enqueued
  end

  it "accepts the pipeline by name" do
    pipeline

    expect(exit_status("--pipeline", "Ingest", "providers=gmail")).to eq(0)
  end

  it "exits 2 without --pipeline" do
    expect(exit_status).to eq(2)
  end

  it "exits 3 for an unknown pipeline" do
    expect(exit_status("--pipeline", "Nope")).to eq(3)
  end

  it "exits 2 for an invalid value" do
    expect(exit_status("--pipeline", pipeline.id.to_s, "providers=nope")).to eq(2)
    expect(Orchestration::PipelineRun.count).to eq(0)
  end

  it "exits 2 for an array item that does not cast to its item type" do
    typed = create(:orchestration_pipeline, initial_input_schema: { "type" => "object", "properties" => {
      "ids" => { "type" => "array", "items" => { "type" => "integer" } } } })

    expect(exit_status("--pipeline", typed.id.to_s, "ids=1,x")).to eq(2)
    expect(Orchestration::PipelineRun.count).to eq(0)
  end

  it "runs inline with --inline" do
    plain = create(:orchestration_pipeline)

    expect(exit_status("--pipeline", plain.id.to_s, "--inline")).to eq(0)
    expect(Orchestration::PipelineRun.last.status).to eq("completed")
  end

  it "starts a single-step run with --step" do
    plain = create(:orchestration_pipeline)
    step = create(:orchestration_step, pipeline: plain, position: 1)

    expect(exit_status("--pipeline", plain.id.to_s, "--step", step.id.to_s)).to eq(0)
    expect(Orchestration::PipelineRun.last.target_step).to eq(step)
  end

  it "is registered as run" do
    expect(PipelineCLI::Commands.get([ "run" ]).command).to eq(described_class)
  end
end

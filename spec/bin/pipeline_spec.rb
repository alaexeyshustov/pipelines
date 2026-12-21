require "rails_helper"
require "open3"

RSpec.describe "bin/pipeline" do # rubocop:disable RSpec/DescribeClass
  def run_cli(*args)
    Open3.capture2e({ "RAILS_ENV" => "test" }, Rails.root.join("bin/pipeline").to_s, *args)
  end

  it "accepts --providers as a comma-separated list" do
    output, = run_cli("test", "--providers", "nope,nada")

    expect(output).to include("ERROR: Unknown provider 'nope'")
  end

  it "accepts a single --providers value" do
    output, = run_cli("test", "--providers", "nope")

    expect(output).to include("ERROR: Unknown provider 'nope'")
  end

  it "sets up providers given with --providers" do
    output, = run_cli("setup", "--providers", "nope")

    expect(output).to include("No setup instructions for 'nope'")
  end

  it "exits 3 for an unknown pipeline of run" do
    output, status = run_cli("run", "--pipeline", "no such pipeline")

    expect(status.exitstatus).to eq(3)
    expect(output).to include("no such pipeline")
  end

  it "lists the options in run --help" do
    output, = run_cli("run", "--help")

    expect(output).to include("--pipeline", "--step", "--inline")
  end
end

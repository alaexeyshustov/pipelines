require "rails_helper"

RSpec.describe Orchestration::Cli::InputPrompter do
  let(:schema) do
    { "type" => "object",
      "required" => %w[providers status date_from limit tags],
      "properties" => {
        "providers" => { "type" => "array", "items" => { "type" => "string", "enum" => %w[gmail yahoo] } },
        "status"    => { "type" => "string", "enum" => %w[active inactive] },
        "date_from" => { "type" => "string", "format" => "date" },
        "limit"     => { "type" => "integer" },
        "tags"      => { "type" => "array", "items" => { "type" => "string" } }
      } }
  end
  let(:fields) { Orchestration::InitialInputCoercer.new(schema).fields.index_by(&:name) }
  let(:output) { StringIO.new }

  def ask(field, answers)
    described_class.new(input: StringIO.new(answers), output:).ask(fields.fetch(field))
  end

  it "names the field and lists the numbered choices of an enum" do
    ask("status", "1\n")

    expect(output.string).to include("status", "1", "active", "2", "inactive")
  end

  it "picks an enum value by number" do
    expect(ask("status", "2\n")).to eq("inactive")
  end

  it "picks an enum value by value" do
    expect(ask("status", "active\n")).to eq("active")
  end

  it "re-asks after an answer that is no choice" do
    expect(ask("status", "9\nnope\ninactive\n")).to eq("inactive")
    expect(output.string.scan("status").size).to be >= 3
  end

  it "accepts several choices for an array of enum" do
    expect(ask("providers", "1,yahoo\n")).to eq("gmail,yahoo")
  end

  it "re-asks after an invalid date" do
    expect(ask("date_from", "yesterday\n2026-12-01\n")).to eq("2026-12-01")
    expect(output.string).to include("date_from")
  end

  it "re-asks after an invalid integer" do
    expect(ask("limit", "many\n7\n")).to eq("7")
  end

  it "re-asks after a blank answer for a required scalar" do
    expect(ask("limit", "\n\n3\n")).to eq("3")
  end

  it "accepts a blank answer for a required array without minItems" do
    expect(ask("tags", "\n")).to be_blank
  end

  it "re-asks after a blank answer for an array with minItems" do
    schema["properties"]["tags"]["minItems"] = 1

    expect(ask("tags", "\na,b\n")).to eq("a,b")
  end

  it "raises Aborted at the end of input" do
    expect { ask("status", "") }.to raise_error(described_class::Aborted)
  end

  it "raises Aborted when the input ends after an invalid answer" do
    expect { ask("limit", "many\n") }.to raise_error(described_class::Aborted)
  end
end

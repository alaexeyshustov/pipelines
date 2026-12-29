require "rails_helper"

RSpec.describe Evaluation::DatasetQuality::Validity do
  let(:schema) do
    { "type" => "object", "required" => [ "email" ], "properties" => { "email" => { "type" => "string" } } }
  end
  let(:good) { { id: 1, input: { "email" => "hi" } } }
  let(:bad) { { id: 2, input: { "email" => 42 } } }

  # samples: [{id:, input:}]; schema: Hash or nil; agent_known: false when the dataset has no resolvable agent.
  def check(samples, schema: self.schema, agent_known: true) = described_class.call(samples:, schema:, agent_known:)

  describe ".call" do
    it "counts valid samples and lists invalid ones with the validator message" do
      expect(check([ good, bad ])).to eq(
        status: "checked", valid: 1, total: 2, invalid: [ { sample_id: 2, error: "data.email must be a string" } ]
      )
    end

    it "reports a missing required key by path" do
      result = check([ { id: 3, input: {} } ])

      expect(result[:invalid]).to eq([ { sample_id: 3, error: "data missing required key: email" } ])
    end

    it "never echoes the input value in an error" do
      result = check([ { id: 4, input: { "email" => "SECRET-VALUE-123" } }, { id: 5, input: { "email" => { "x" => "SECRET-VALUE-123" } } } ])

      expect(result[:invalid].pluck(:error).join).not_to include("SECRET-VALUE-123")
    end

    it "treats a nil schema as no_schema, without checking" do
      expect(check([ good, bad ], schema: nil)).to eq(status: "no_schema", valid: nil, total: 2, invalid: [])
    end

    it "reports no_agent when the agent is unknown, even with a schema" do
      expect(check([ good ], agent_known: false)).to eq(status: "no_agent", valid: nil, total: 1, invalid: [])
    end

    it "handles an empty sample list" do
      expect(check([])).to eq(status: "checked", valid: 0, total: 0, invalid: [])
    end
  end
end

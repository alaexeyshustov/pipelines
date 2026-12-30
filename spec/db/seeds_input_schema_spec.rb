require "rails_helper"
require_relative "../evals/evaluation/regression/emails_classifier_evaluation"

RSpec.describe "Seeds: agent input_schema" do # rubocop:disable RSpec/DescribeClass
  before { Prosopite.pause { load Rails.root.join("db/seeds.rb") } }

  def validate!(agent, input)
    Orchestration::SchemaValidator.new(agent.input_schema).validate!(JSON.parse(JSON.generate(input)))
  end

  def schema_text(agent) = JSON.generate(agent.input_schema)

  describe "Orchestration::Agents::EmailsClassifier" do
    subject(:agent) { Orchestration::Agent.find_by!(name: "Orchestration::Agents::EmailsClassifier") }

    it "has an object input_schema requiring emails" do
      expect(agent.input_schema).to include("type" => "object", "required" => include("emails"))
      expect(agent.input_schema.dig("properties", "emails", "type")).to eq("array")
    end

    it "is loose: no enum and no additionalProperties" do
      expect(schema_text(agent)).not_to match(/"enum"|additionalProperties/)
    end

    it "accepts emails with an id and a subject" do
      expect { validate!(agent, { emails: [ { id: "m1", subject: "Hi" } ] }) }.not_to raise_error
    end

    it "accepts extra keys and Yahoo integer ids" do
      expect { validate!(agent, { emails: [ { id: 7, subject: "Hi", from: "a@b.c" } ], extra: 1 }) }.not_to raise_error
    end

    it "rejects input without emails" do
      expect { validate!(agent, {}) }.to raise_error(Orchestration::SchemaValidator::Error, /emails/)
    end

    it "rejects emails that are not an array" do
      expect { validate!(agent, { emails: "x" }) }.to raise_error(Orchestration::SchemaValidator::Error)
    end

    it "rejects an email without a subject or id" do
      expect { validate!(agent, { emails: [ { id: "m1" } ] }) }.to raise_error(Orchestration::SchemaValidator::Error, /subject/)
      expect { validate!(agent, { emails: [ { subject: "s" } ] }) }.to raise_error(Orchestration::SchemaValidator::Error, /id/)
    end

    it "accepts every golden input of the regression gate" do
      inputs = Evaluation::Regression::EmailsClassifierEvaluation.cases.map(&:inputs)

      expect(inputs).not_to be_empty
      expect(agent.input_schema).to be_present
      inputs.each { |input| expect { validate!(agent, input) }.not_to raise_error }
    end
  end

  describe "Orchestration::Agents::RecordsNormalizer" do
    subject(:agent) { Orchestration::Agent.find_by!(name: "Orchestration::Agents::RecordsNormalizer") }

    let(:valid_input) do
      { records_to_normalize: [ { "company" => "Google Inc." } ], destination_table: "applications", columns_to_normalize: %w[company] }
    end

    it "has an object input_schema requiring the three documented keys" do
      expect(agent.input_schema).to include("type" => "object")
      expect(agent.input_schema["required"]).to match_array(%w[records_to_normalize destination_table columns_to_normalize])
    end

    it "is loose: no enum and no additionalProperties" do
      expect(schema_text(agent)).not_to match(/"enum"|additionalProperties/)
    end

    it "accepts a valid input" do
      expect { validate!(agent, valid_input) }.not_to raise_error
    end

    it "leaves records_to_normalize items open (strings, hashes, numbers)" do
      expect { validate!(agent, valid_input.merge(records_to_normalize: [ "a", { "b" => 1 }, 3 ])) }.not_to raise_error
    end

    it "types the other keys" do
      expect { validate!(agent, valid_input.merge(destination_table: 5)) }.to raise_error(Orchestration::SchemaValidator::Error, /destination_table/)
      expect { validate!(agent, valid_input.merge(columns_to_normalize: "company")) }.to raise_error(Orchestration::SchemaValidator::Error, /columns_to_normalize/)
      expect { validate!(agent, valid_input.merge(records_to_normalize: "x")) }.to raise_error(Orchestration::SchemaValidator::Error, /records_to_normalize/)
    end

    it "requires each documented key" do
      %i[records_to_normalize destination_table columns_to_normalize].each do |key|
        expect { validate!(agent, valid_input.except(key)) }.to raise_error(Orchestration::SchemaValidator::Error, /#{key}/)
      end
    end
  end

  it "is idempotent when seeds run again" do
    agent = Orchestration::Agent.find_by!(name: "Orchestration::Agents::EmailsClassifier")
    seeded = agent.input_schema

    Prosopite.pause { load Rails.root.join("db/seeds.rb") }

    expect(agent.reload.input_schema).to eq(seeded)
  end

  it "replaces an input_schema set by an operator when seeds run again" do
    agent = Orchestration::Agent.find_by!(name: "Orchestration::Agents::EmailsClassifier")
    seeded = agent.input_schema
    agent.update!(input_schema: { "type" => "object" })

    Prosopite.pause { load Rails.root.join("db/seeds.rb") }

    expect(agent.reload.input_schema).to eq(seeded)
  end
end

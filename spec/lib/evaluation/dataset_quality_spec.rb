require "rails_helper"

RSpec.describe Evaluation::DatasetQuality do
  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:schema) { { "type" => "object", "required" => [ "email" ], "properties" => { "email" => { "type" => "string" } } } }
  let(:dataset) { create(:evaluation_dataset, agent_name:) }

  def add_sample(input: { "email" => "a" }, dataset: self.dataset, **attrs) = create(:evaluation_dataset_sample, dataset:, input:, **attrs)

  def graded(sample, model:, passed:)
    prompt = create(:orchestration_prompt, name: agent_name)
    experiment = create(:evaluation_experiment, dataset:, prompt:, status: :completed, sample_model: model)
    run = create(:evaluation_sample, experiment:, prompt:, dataset_sample: sample)
    create(:evaluation_evaluation_result, sample: run, dataset_sample: sample, experiment:, passed:)
  end

  def report = described_class.call(dataset:)

  describe ".call" do
    before { create(:orchestration_agent, name: agent_name, input_schema: schema) }

    it "returns a report with every section" do
      add_sample

      expect(report).to have_attributes(
        dataset_id: dataset.id, sample_count: 1,
        validity: include(status: "checked", valid: 1, total: 1),
        duplicates: { exact: [], conflicting: [], cross_dataset: [] },
        discrimination: include(status: "insufficient")
      )
    end

    it "exposes plain hashes through #to_h" do
      expect(report.to_h.keys).to eq(%i[dataset_id sample_count validity duplicates discrimination])
    end

    it "looks at active samples only" do
      add_sample(input: { "email" => 1 }, retired_at: Time.current)
      add_sample(input: { "email" => "dup" }, retired_at: Time.current)
      add_sample(input: { "email" => "dup" })

      expect(report).to have_attributes(sample_count: 1, validity: include(valid: 1, total: 1, invalid: []),
                                        duplicates: include(exact: []))
    end

    it "reports invalid samples by id" do
      bad = add_sample(input: { "email" => 1 })

      expect(report.validity[:invalid]).to eq([ { sample_id: bad.id, error: "data.email must be a string" } ])
    end

    it "finds duplicates and cross-dataset matches among the agent's other datasets" do
      first = add_sample
      second = add_sample(input: { "email" => "a" }, expected_tool_calls: nil)
      other = add_sample(dataset: create(:evaluation_dataset, agent_name:))
      add_sample(dataset: create(:evaluation_dataset, agent_name: "Other::Agent"))

      expect(report.duplicates).to include(
        exact: [ { sample_ids: [ first.id, second.id ] } ],
        cross_dataset: [ { sample_id: first.id, other: [ { dataset_id: other.dataset_id, sample_id: other.id } ] },
                         { sample_id: second.id, other: [ { dataset_id: other.dataset_id, sample_id: other.id } ] } ]
      )
    end

    it "labels samples by how the variants graded them" do
      sample = add_sample
      graded(sample, model: "a", passed: true)
      graded(sample, model: "b", passed: false)

      expect(report.discrimination).to include(status: "ok", variants: 2, labels: include(mixed: [ sample.id ]))
    end

    it "adds nothing from an experiment pinned to a retired sample" do
      graded(add_sample(retired_at: Time.current), model: "a", passed: true)

      expect(report.discrimination).to include(status: "insufficient", experiments: 0)
    end

    it "reports no_agent for an unknown agent" do
      unknown = create(:evaluation_dataset, agent_name: "Not::AnAgent")
      add_sample(dataset: unknown)

      expect(described_class.call(dataset: unknown).validity).to include(status: "no_agent", total: 1)
    end

    it "reports no_agent and nil cross_dataset for a dataset without an agent_name" do
      nameless = create(:evaluation_dataset, agent_name: nil)
      add_sample(dataset: nameless)

      expect(described_class.call(dataset: nameless)).to have_attributes(
        validity: include(status: "no_agent"), duplicates: include(cross_dataset: nil)
      )
    end

    it "reports no_schema for an agent without an input schema" do
      create(:orchestration_agent, name: "Plain::Agent", input_schema: nil)
      plain = create(:evaluation_dataset, agent_name: "Plain::Agent")
      add_sample(dataset: plain)

      expect(described_class.call(dataset: plain).validity).to include(status: "no_schema")
    end

    it "writes nothing" do
      add_sample

      expect { report }.to not_change(Evaluation::DatasetSample, :count).and(not_change(Evaluation::Dataset, :count))
    end
  end
end

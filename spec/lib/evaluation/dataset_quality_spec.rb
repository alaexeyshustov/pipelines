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

    it "exposes plain hashes through #to_h, with the semantic keys last" do
      expect(report.to_h.keys).to eq(%i[dataset_id sample_count validity duplicates discrimination near_duplicates diversity realism coverage agreement])
    end

    describe "semantic" do
      include EmbeddingHelpers

      # Contract: call(dataset:, semantic: false). Semantic checks run only with semantic: true; otherwise
      # near_duplicates, diversity and realism are nil and no embedding is touched.
      let(:semantic_result) do
        { near_duplicates: { status: "ok", pairs: [] }, diversity: { status: "ok", mean_distance: 0.5, samples: 2 },
          realism: { status: "no_production", mean: nil, min: nil, least_realistic: [] },
          coverage: { status: "no_hints", hints: [], uncovered: [] } }
      end

      before { add_sample }

      it "leaves the semantic sections nil and never embeds by default" do
        allow(Evaluation::DatasetQuality::Semantic).to receive(:call)
        allow(Embeddings::Embed).to receive(:call)

        expect(report).to have_attributes(near_duplicates: nil, diversity: nil, realism: nil, coverage: nil)
        expect(Evaluation::DatasetQuality::Semantic).not_to have_received(:call)
        expect(Embeddings::Embed).not_to have_received(:call)
      end

      it "adds the semantic sections with semantic: true" do
        allow(Evaluation::DatasetQuality::Semantic).to receive(:call).with(dataset:).and_return(semantic_result)

        expect(described_class.call(dataset:, semantic: true)).to have_attributes(semantic_result)
      end

      it "adds coverage for the dataset's hints with semantic: true", :aggregate_failures do
        dataset.update!(metadata: { "hints" => [ "spam" ] })
        stub_ollama_embeddings(unit_vector(0))
        stub_replies JSON.generate(hints: [ { hint: "spam", covered: false, sample_ids: [] } ])

        expect(described_class.call(dataset:, semantic: true).coverage)
          .to eq(status: "ok", hints: [ { hint: "spam", covered: false, sample_ids: [] } ], uncovered: [ "spam" ])
      end

      it "leaves coverage nil and makes no chat call by default", :aggregate_failures do
        dataset.update!(metadata: { "hints" => [ "spam" ] })
        stub_replies "{}"

        expect(report.coverage).to be_nil
        expect(asked_chats).to be_empty
      end

      it "keeps the other sections when embedding is unavailable" do
        allow(Embeddings::Embed).to receive(:call).and_raise(Faraday::ConnectionFailed, "down")

        expect(described_class.call(dataset:, semantic: true)).to have_attributes(
          validity: include(status: "checked"), near_duplicates: { status: "unavailable", error: "Faraday::ConnectionFailed" }
        )
      end

      it "excludes exact duplicates from near-duplicate pairs" do
        add_sample
        stub_ollama_embeddings(unit_vector(0))

        expect(described_class.call(dataset:, semantic: true)).to have_attributes(
          duplicates: include(exact: [ include(:sample_ids) ]), near_duplicates: { status: "ok", pairs: [] }
        )
      end
    end

    describe "agreement" do
      # Always computed (DB only), with or without semantic: true. Statuses:
      #   not_applicable  the dataset is itself production (source db with a source_run_id sample)
      #   no_production   nil agent_name, or no production dataset for the agent
      #   otherwise       Agreement.call(rows: this dataset's rows, production_rows: the production datasets' rows)
      let(:production) { create(:evaluation_dataset, agent_name:, source: "db") }

      let(:prompt) { create(:orchestration_prompt, name: agent_name) }

      def grade_variants(dataset, passes_by_model)
        samples = Array.new(4) { |i| create(:evaluation_dataset_sample, dataset:, source_run_id: dataset == production ? 500 + i : nil) }
        passes_by_model.each do |model, passes|
          experiment = create(:evaluation_experiment, dataset:, prompt:, status: :completed, sample_model: model)
          samples.each_with_index do |sample, i|
            run = create(:evaluation_sample, experiment:, prompt:, dataset_sample: sample)
            create(:evaluation_evaluation_result, sample: run, dataset_sample: sample, experiment:, passed: i < passes)
          end
        end
      end

      it "is no_production when the agent has no production dataset" do
        add_sample

        expect(report.agreement).to eq(status: "no_production")
      end

      it "is no_production for a dataset without an agent_name" do
        nameless = create(:evaluation_dataset, agent_name: nil)
        add_sample(dataset: nameless)

        expect(described_class.call(dataset: nameless).agreement).to eq(status: "no_production")
      end

      it "is no_production when the production dataset's seeded samples are retired" do
        add_sample(dataset: production, source_run_id: 3, retired_at: Time.current)

        expect(report.agreement).to eq(status: "no_production")
      end

      it "is not_applicable on a production dataset, even when another production dataset exists" do
        own = create(:evaluation_dataset, agent_name:, source: "db")
        add_sample(dataset: own, source_run_id: 4)
        add_sample(dataset: production, source_run_id: 3)

        expect(described_class.call(dataset: own).agreement).to eq(status: "not_applicable")
      end

      it "is insufficient when fewer than three variants are graded on both sides", :aggregate_failures do
        add_sample(dataset: production, source_run_id: 3)
        grade_variants(production, "a" => 4, "b" => 0)
        grade_variants(dataset, "a" => 4, "b" => 0)

        expect(report.agreement).to include(status: "insufficient", shared_variants: 2)
      end

      it "compares this dataset's variants with the production datasets' variants", :aggregate_failures do
        add_sample(dataset: production, source_run_id: 3)
        grade_variants(production, "a" => 4, "b" => 2, "c" => 0)
        grade_variants(dataset, "a" => 3, "b" => 2, "c" => 1)

        expect(report.agreement).to include(status: "ok", shared_variants: 3, pairs: 3, agreeing_pairs: 3, ties: 0, agreement: 1.0)
      end

      it "is also computed with semantic: true" do
        allow(Evaluation::DatasetQuality::Semantic).to receive(:call).and_return(near_duplicates: nil, diversity: nil, realism: nil, coverage: nil)
        add_sample

        expect(described_class.call(dataset:, semantic: true).agreement).to eq(status: "no_production")
      end

      it "makes no embedding or chat call" do
        allow(Embeddings::Embed).to receive(:call)
        add_sample

        report
        expect(Embeddings::Embed).not_to have_received(:call)
      end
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

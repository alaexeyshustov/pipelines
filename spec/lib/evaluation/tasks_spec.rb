require "rails_helper"
require "rake"

RSpec.describe Evaluation::Tasks do
  let(:out) { StringIO.new }
  let(:agent_name) { "Emails::ClassifyAgent" }

  describe ".extract_metrics" do
    before do
      allow(Evaluation::MetricExtractor).to receive(:call).with(agent_name)
                                                          .and_return([ { "name" => "tone", "description" => "Polite" } ])
    end

    it "prints each candidate metric" do
      described_class.extract_metrics(agent_name, out:)
      expect(out.string).to eq("name: tone\ndescription: Polite\n---\n")
    end

    it "requires an agent name" do
      expect { described_class.extract_metrics(nil, out:) }
        .to raise_error(ArgumentError, "Usage: rake evaluation:extract_metrics[AgentName]")
    end
  end

  describe ".seed_metrics" do
    before do
      allow(Evaluation::MetricSeeder).to receive(:call).with(agent_name:)
                                                       .and_return(Evaluation::MetricSeeder::Result.new(created: 2, updated: 1))
    end

    it "prints the counts" do
      described_class.seed_metrics(agent_name, out:)
      expect(out.string).to eq("Seeded metrics for #{agent_name}: 2 created, 1 updated.\n")
    end
  end

  describe ".import_datasets" do
    let(:root) { Pathname(Dir.mktmpdir) }
    let(:fixture) { file_fixture("evaluation/datasets/classify_agent/classifier_basics.jsonl") }
    let(:good) { root.join("classify_agent/classifier_basics.jsonl") }
    let(:bad) { root.join("classify_agent/broken.jsonl") }

    before do
      FileUtils.mkdir_p(good.dirname)
      FileUtils.cp(fixture, good)
    end

    after { FileUtils.rm_rf(root) }

    it "imports every file under the root when no path is given and reports each one" do
      described_class.import_datasets(nil, out:, root:)

      expect(out.string).to include("classify_agent/classifier_basics.jsonl: 3 created, 0 retired, 0 unretired")
      expect(Evaluation::Dataset.find_by!(source_path: "classify_agent/classifier_basics.jsonl")).to be_source_file
    end

    it "imports a single file given by path" do
      described_class.import_datasets(good.to_s, out:, root:)

      expect(out.string).to include("3 created")
    end

    it "keeps going after a bad file, reports it, and raises at the end" do
      bad.write("{broken\n")

      expect { described_class.import_datasets(nil, out:, root:) }.to raise_error(StandardError, /1.*(failed|error)/i)

      expect(out.string).to include("classify_agent/broken.jsonl")
      expect(Evaluation::Dataset.find_by(source_path: "classify_agent/classifier_basics.jsonl")).to be_present
    end

    it "refuses a path outside the datasets root" do
      outside = Pathname(Dir.mktmpdir).join("classify_agent/classifier_basics.jsonl")
      FileUtils.mkdir_p(outside.dirname)
      FileUtils.cp(fixture, outside)

      expect { described_class.import_datasets(outside.to_s, out:, root:) }.to raise_error(StandardError, /outside/i)
      expect(Evaluation::Dataset.count).to eq(0)
    ensure
      FileUtils.remove_entry(outside.dirname.dirname) if outside
    end

    it "reports a missing root as having no files instead of failing" do
      FileUtils.remove_entry(root)

      expect { described_class.import_datasets(nil, out:, root:) }.not_to raise_error
      expect(out.string).to match(/no dataset files/i)
    end

    it "lists each failed file with its reason in the final error, and reports the good file's counts first" do
      bad.write("{broken\n")
      other = root.join("classify_agent/other.jsonl")
      other.write("")

      expect { described_class.import_datasets(nil, out:, root:) }
        .to raise_error(Evaluation::DatasetFile::Error, %r{2 dataset file\(s\) failed.*broken\.jsonl: line 1.*other\.jsonl}m)
      expect(out.string).to include("classify_agent/broken.jsonl: FAILED line 1")
      expect(out.string).to include("classify_agent/classifier_basics.jsonl: 3 created")
    end

    it "prints retired and unretired counts on a re-run" do
      described_class.import_datasets(nil, out:, root:)
      good.write(good.read.lines.first(3).join)
      out.truncate(0)
      out.rewind

      described_class.import_datasets(nil, out:, root:)

      expect(out.string).to include("0 created, 1 retired, 0 unretired")
    end

    it "skips files that are not .jsonl" do
      root.join("classify_agent/notes.txt").write("not a dataset")
      root.join("classify_agent/.hidden.jsonl.1234.tmp").write("temp leftovers")

      described_class.import_datasets(nil, out:, root:)

      expect(out.string.lines.size).to eq(1)
    end

    it "resolves a relative path against the Rails root and still refuses it outside the datasets root" do
      expect { described_class.import_datasets("spec/fixtures/files/evaluation/datasets/classify_agent/classifier_basics.jsonl", out:, root:) }
        .to raise_error(Evaluation::DatasetFile::Error, /outside/)
    end

    it "keeps going after a file with invalid UTF-8 bytes" do
      root.join("classify_agent/binary.jsonl").binwrite("\xff\xfe{\n".b)

      expect { described_class.import_datasets(nil, out:, root:) }
        .to raise_error(Evaluation::DatasetFile::Error, /1 dataset file/)
      expect(Evaluation::Dataset.find_by(source_path: "classify_agent/classifier_basics.jsonl")).to be_present
    end

    it "keeps going after a directory named like a dataset file" do
      FileUtils.mkdir_p(root.join("classify_agent/folder.jsonl"))

      expect { described_class.import_datasets(nil, out:, root:) }
        .to raise_error(Evaluation::DatasetFile::Error, /1 dataset file/)
      expect(Evaluation::Dataset.find_by(source_path: "classify_agent/classifier_basics.jsonl")).to be_present
    end
  end

  describe ".export_dataset" do
    let(:root) { Pathname(Dir.mktmpdir) }
    let(:dataset) { create(:evaluation_dataset, name: "Classifier basics", agent_name: agent_name) }

    before { create(:evaluation_dataset_sample, dataset:, input: { "emails" => [ { "id" => "m1", "subject" => "Hi" } ] }) }

    after { FileUtils.remove_entry(root) }

    it "writes the file and prints its path" do
      described_class.export_dataset(dataset.id.to_s, out:, root:)

      expect(root.join("classify_agent/classifier_basics.jsonl")).to exist
      expect(out.string).to include("classify_agent/classifier_basics.jsonl")
    end

    it "requires an id" do
      expect { described_class.export_dataset(nil, out:, root:) }
        .to raise_error(ArgumentError, "Usage: rake evaluation:export_dataset[id]")
    end

    it "raises for an unknown id" do
      expect { described_class.export_dataset("0", out:, root:) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "names the dataset in a refusal about missing active samples" do
      dataset.dataset_samples.update_all(retired_at: Time.current)

      expect { described_class.export_dataset(dataset.id.to_s, out:, root:) }
        .to raise_error(Evaluation::DatasetFile::Error, /dataset #{dataset.id} has no active samples/)
      expect(out.string).to eq("")
    end

    it "prints nothing when the export is refused" do
      dataset.dataset_samples.first.update!(source_run_id: 5)

      expect { described_class.export_dataset(dataset.id.to_s, out:, root:) }.to raise_error(Evaluation::DatasetFile::Error, /source_run_id/)
      expect(out.string).to eq("")
    end

    it "lets an exporter refusal through" do
      dataset.dataset_samples.first.update!(source_run_id: 5)

      expect { described_class.export_dataset(dataset.id.to_s, out:, root:) }.to raise_error(Evaluation::DatasetFile::Error)
    end
  end

  describe ".draft_input_schema" do
    let(:err) { StringIO.new }
    let(:inputs) do
      [ { "emails" => [ { "id" => "a", "subject" => "Hi" } ] }, { "emails" => [ { "id" => "b", "subject" => "Yo" } ] } ]
    end
    let(:dataset) { create(:evaluation_dataset, name: agent_name, agent_name: agent_name) }
    let(:llm_draft) { { "type" => "object", "required" => [ "from_llm" ] } }

    before do
      create(:orchestration_agent, name: agent_name)
    end

    def stub_drafter = allow(Evaluation::SchemaDrafter).to receive(:call).with(agent_name).and_return(llm_draft)

    def draft_schema = described_class.draft_input_schema(agent_name, out:, err:)

    context "with run-derived samples" do
      before do
        stub_drafter
        inputs.each_with_index { |input, i| create(:evaluation_dataset_sample, dataset:, input:, source_run_id: i + 1) }
      end

      it "prints the inferred schema as JSON on stdout" do
        draft_schema

        expect(JSON.parse(out.string)).to eq(Evaluation::SchemaInference.call(inputs))
      end

      it "names the inference source on stderr and keeps it off stdout" do
        draft_schema

        expect(err.string).to match(/infer/i)
        expect(out.string).not_to match(/infer/i)
      end

      it "does not call the LLM" do
        draft_schema

        expect(Evaluation::SchemaDrafter).not_to have_received(:call)
      end

      it "ignores retired, synthetic (no run) and file-dataset samples" do
        create(:evaluation_dataset_sample, dataset:, input: { "retired" => 1 }, source_run_id: 9, retired_at: Time.current)
        create(:evaluation_dataset_sample, dataset:, input: { "synthetic" => 1 }, source_run_id: nil)
        file_dataset = create(:evaluation_dataset, name: agent_name, source: "file", source_path: "classify_agent/classify_agent.jsonl")
        create(:evaluation_dataset_sample, dataset: file_dataset, input: { "filed" => 1 }, source_run_id: 10)

        draft_schema

        expect(JSON.parse(out.string)).to eq(Evaluation::SchemaInference.call(inputs))
      end

      it "writes nothing to the database" do
        expect { draft_schema }.to not_change(Orchestration::Agent, :count)
          .and(not_change { Orchestration::Agent.find_by!(name: agent_name).input_schema })
          .and(not_change(Evaluation::DatasetSample, :count))
      end
    end

    context "without run-derived samples" do
      before do
        stub_drafter
        create(:evaluation_dataset_sample, dataset:, input: { "x" => 1 }, source_run_id: nil)
      end

      it "prints the LLM draft and says so on stderr" do
        draft_schema

        expect(JSON.parse(out.string)).to eq(llm_draft)
        expect(err.string).to match(/llm|draft/i)
      end

      it "writes nothing to the database" do
        expect { draft_schema }.to not_change(Orchestration::Agent, :count)
          .and(not_change { Orchestration::Agent.find_by!(name: agent_name).input_schema })
      end
    end

    context "without any dataset" do
      before { stub_drafter }

      it "falls back to the LLM draft" do
        draft_schema

        expect(JSON.parse(out.string)).to eq(llm_draft)
      end
    end

    it "requires an agent name" do
      expect { described_class.draft_input_schema(nil, out:, err:) }
        .to raise_error(ArgumentError, "Usage: rake evaluation:draft_input_schema[AgentName]")
    end

    it "raises ArgumentError for an unknown agent" do
      expect { described_class.draft_input_schema("Not::AnAgent", out:, err:) }
        .to raise_error(ArgumentError, /Unknown agent: Not::AnAgent/)
      expect(out.string).to eq("")
    end
  end

  describe "rake evaluation:draft_input_schema" do
    let(:task) { Rake::Task["evaluation:draft_input_schema"] }

    before do
      Rake::Task.define_task(:environment) unless Rake::Task.task_defined?(:environment)
      load Rails.root.join("lib/tasks/evaluation.rake") unless Rake::Task.task_defined?("evaluation:draft_input_schema")
      task.reenable
      allow(described_class).to receive(:draft_input_schema)
    end

    it "passes the agent name to the task" do
      task.invoke(agent_name)

      expect(described_class).to have_received(:draft_input_schema).with(agent_name)
    end
  end

  describe ".dataset_quality" do
    let(:err) { StringIO.new }
    let(:dataset) { create(:evaluation_dataset, agent_name:) }

    before do
      create(:orchestration_agent, name: agent_name, input_schema: { "type" => "object", "required" => [ "email" ] })
      create(:evaluation_dataset_sample, dataset:, input: { "email" => "a" })
      create(:evaluation_dataset_sample, dataset:, input: { "other" => "b" })
    end

    def run_task(id = dataset.id) = described_class.dataset_quality(id, out:, err:)

    it "prints the report as pretty JSON on stdout" do
      run_task

      expect(out.string).to eq(JSON.pretty_generate(JSON.parse(Evaluation::DatasetQuality.call(dataset:).to_h.to_json)) + "\n")
    end

    it "stays cheap: no semantic checks and no embedding calls", :aggregate_failures do
      allow(Embeddings::Embed).to receive(:call)
      allow(Evaluation::DatasetQuality).to receive(:call).and_call_original
      dataset.update!(metadata: { "hints" => [ "spam" ] })
      stub_replies "{}"

      run_task
      expect(asked_chats).to be_empty

      expect(Evaluation::DatasetQuality).to have_received(:call).with(dataset:, semantic: false)
      expect(Embeddings::Embed).not_to have_received(:call)
      expect(JSON.parse(out.string)).to include("near_duplicates" => nil, "diversity" => nil, "realism" => nil, "coverage" => nil)
    end

    it "includes the agreement section, computed without semantic checks" do
      run_task

      expect(JSON.parse(out.string)).to include("agreement" => { "status" => "no_production" })
    end

    it "prints one summary line on stderr and keeps it off stdout" do
      run_task

      expect(err.string.lines.size).to eq(1)
      expect(err.string).to match(/finding/i).and match(/experiment/i).and match(/variant/i)
      expect(out.string).not_to match(/finding/i)
    end

    it "accepts the id as a string" do
      run_task(dataset.id.to_s)

      expect(JSON.parse(out.string)).to include("dataset_id" => dataset.id)
    end

    it "does not fail on findings" do
      expect { run_task }.not_to raise_error
    end

    it "writes nothing to the database" do
      expect { run_task }.to not_change(Evaluation::DatasetSample, :count).and(not_change(Evaluation::Dataset, :count))
    end

    it "raises ArgumentError without an id" do
      expect { run_task(nil) }.to raise_error(ArgumentError, "Usage: rake evaluation:dataset_quality[id]")
    end

    it "raises RecordNotFound for an unknown id" do
      expect { run_task(0) }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "rake evaluation:dataset_quality" do
    let(:task) { Rake::Task["evaluation:dataset_quality"] }

    before do
      Rake::Task.define_task(:environment) unless Rake::Task.task_defined?(:environment)
      load Rails.root.join("lib/tasks/evaluation.rake") unless Rake::Task.task_defined?("evaluation:dataset_quality")
      task.reenable
      allow(described_class).to receive(:dataset_quality)
    end

    it "passes the id to the task" do
      task.invoke("5")

      expect(described_class).to have_received(:dataset_quality).with("5")
    end
  end

  describe ".sweep_gate_cassettes" do
    let(:library) { Pathname(Dir.mktmpdir) }
    let(:dir) { library.join("evals") }
    let(:evaluation) { Evaluation::Regression::EmailsClassifierEvaluation }
    let(:kept_name) { evaluation.cassette_names.first }
    let(:kept) { library.join("#{kept_name}.yml") }
    let(:orphan) { library.join("evals/emails_classifier/#{'b' * 64}-m_1.yml") }

    def sweep(**options)
      described_class.sweep_gate_cassettes(out:, dir:, evaluations: [ evaluation ], **options)
    end

    before do
      require Rails.root.join("spec/evals/evaluation/regression/emails_classifier_evaluation")
      [ kept, orphan ].each do |path|
        FileUtils.mkdir_p(path.dirname)
        FileUtils.touch(path)
      end
    end

    after { FileUtils.remove_entry(library) }

    it "prints orphans and a count without deleting by default" do
      sweep

      expect(out.string).to eq("#{orphan}\n1 orphaned cassette(s).\n")
      expect(orphan).to exist
      expect(kept).to exist
    end

    it "reports removal in the summary with remove: true" do
      sweep(remove: true)

      expect(out.string).to eq("#{orphan}\n1 orphaned cassette(s) removed.\n")
    end

    it "prints only a zero count when nothing is orphaned" do
      FileUtils.rm(orphan)

      sweep(remove: true)

      expect(out.string).to eq("0 orphaned cassette(s) removed.\n")
      expect(kept).to exist
    end

    it "treats cassettes of every agent under the directory as orphans unless referenced" do
      other = library.join("evals/other_agent/#{'c' * 64}-m_1.yml")
      FileUtils.mkdir_p(other.dirname)
      FileUtils.touch(other)

      sweep(remove: true)

      expect(other).not_to exist
      expect(out.string).to include("2 orphaned cassette(s) removed.")
    end

    it "deletes orphans, and only orphans, with remove: true" do
      sweep(remove: true)

      expect(orphan).not_to exist
      expect(kept).to exist
    end

    it "keeps a case's cassette recorded under another model" do
      key = kept_name.delete_prefix("evals/emails_classifier/")[/\A\h{64}/]
      other_model = library.join("evals/emails_classifier/#{key}-some_other_model.yml")
      FileUtils.touch(other_model)

      sweep(remove: true)

      expect(other_model).to exist
      expect(out.string).to include("1 orphaned cassette(s) removed.")
    end

    it "refuses to remove anything when no case is referenced, and says so" do
      described_class.sweep_gate_cassettes(remove: true, out:, dir:, evaluations: [])

      expect(out.string).to match(/refusing to remove.*no case is referenced/i)
      expect(orphan).to exist
      expect(kept).to exist
    end

    it "still lists orphans without removing when no case is referenced" do
      described_class.sweep_gate_cassettes(out:, dir:, evaluations: [])

      expect(out.string).to include(orphan.to_s)
      expect(orphan).to exist
    end

    describe "with check: true" do
      it "prints orphans, then raises" do
        expect { sweep(check: true) }.to raise_error(/1 orphaned cassette/)

        expect(out.string).to include(orphan.to_s)
      end

      it "leaves files alone" do
        expect { sweep(check: true) }.to raise_error(/orphaned/)

        expect([ orphan.exist?, kept.exist? ]).to eq([ true, true ])
      end

      it "returns quietly with a zero count when nothing is orphaned" do
        FileUtils.rm(orphan)

        expect { sweep(check: true) }.not_to raise_error
        expect(out.string).to eq("0 orphaned cassette(s).\n")
      end

      it "raises when no case is referenced" do
        expect { described_class.sweep_gate_cassettes(check: true, out:, dir:, evaluations: []) }
          .to raise_error(/no case is referenced/i)
      end

      it "does not raise without check, even with orphans" do
        expect { sweep }.not_to raise_error
      end
    end

    context "with the default evaluations" do
      before do
        gate_agent = stub_const("DatasetlessGateAgent", Class.new { def self.model = { model: "m:1" } })
        stub_const("DatasetlessGateEvaluation", Class.new(Evaluation::Regression::AgentEvaluation) { agent gate_agent })
      end

      it "skips evaluation classes that have no dataset" do
        expect { described_class.sweep_gate_cassettes(out:, dir:) }.not_to raise_error
      end
    end
  end

  describe "rake evaluation:sweep_gate_cassettes" do
    let(:task) { Rake::Task["evaluation:sweep_gate_cassettes"] }

    before do
      Rake::Task.define_task(:environment) unless Rake::Task.task_defined?(:environment)
      load Rails.root.join("lib/tasks/evaluation.rake") unless Rake::Task.task_defined?("evaluation:sweep_gate_cassettes")
      task.reenable
      allow(described_class).to receive(:sweep_gate_cassettes)
    end

    it "lists only by default" do
      task.invoke

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: false, check: false)
    end

    it "removes when given the remove argument" do
      task.invoke("remove")

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: true, check: false)
    end

    it "only checks when given the check argument" do
      task.invoke("check")

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: false, check: true)
    end

    it "does not remove for any other argument" do
      task.invoke("yes")

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: false, check: false)
    end
  end
end

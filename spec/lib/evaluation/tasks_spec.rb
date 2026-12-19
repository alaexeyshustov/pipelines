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

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: false)
    end

    it "removes when given the remove argument" do
      task.invoke("remove")

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: true)
    end

    it "does not remove for any other argument" do
      task.invoke("yes")

      expect(described_class).to have_received(:sweep_gate_cassettes).with(remove: false)
    end
  end
end

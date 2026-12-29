require "rails_helper"

RSpec.describe Evaluation::Experiment do
  describe "schema" do
    it "does not have a runner_class column" do
      expect(described_class.column_names).not_to include("runner_class")
    end

    it "does not have an evaluator_classes column" do
      expect(described_class.column_names).not_to include("evaluator_classes")
    end
  end

  describe "#runner_model" do
    let(:prompt) { create(:orchestration_prompt, name: "Orchestration::Agents::EmailsClassifier") }

    it "prefers the pipeline model recorded in metadata" do
      create(:orchestration_agent, name: prompt.name, model: "agent-model")
      experiment = build(:evaluation_experiment, prompt:, metadata: { "pipeline_model" => "pipeline-model" })

      expect(experiment.runner_model).to eq("pipeline-model")
    end

    it "falls back to the model of the agent named by the prompt" do
      create(:orchestration_agent, name: prompt.name, model: "agent-model")
      experiment = build(:evaluation_experiment, prompt:, metadata: {})

      expect(experiment.runner_model).to eq("agent-model")
    end

    it "is nil when no agent matches the prompt" do
      experiment = build(:evaluation_experiment, prompt:, metadata: {})

      expect(experiment.runner_model).to be_nil
    end
  end

  describe ".completed_for_prompt_name" do
    let(:prompt) { create(:orchestration_prompt, name: "classifier") }
    let(:other_prompt) { create(:orchestration_prompt, name: "summarizer") }

    it "returns completed experiments matching the prompt name" do
      match = create(:evaluation_experiment, prompt: prompt, status: "completed")
      create(:evaluation_experiment, prompt: prompt, status: "pending")
      create(:evaluation_experiment, prompt: other_prompt, status: "completed")

      expect(described_class.completed_for_prompt_name("classifier")).to contain_exactly(match)
    end

    it "excludes experiments for a different prompt name" do
      create(:evaluation_experiment, prompt: other_prompt, status: "completed")

      expect(described_class.completed_for_prompt_name("classifier")).to be_empty
    end

    it "excludes non-completed experiments for the same prompt name" do
      create(:evaluation_experiment, prompt: prompt, status: "running")

      expect(described_class.completed_for_prompt_name("classifier")).to be_empty
    end
  end

  describe ".sibling_for_prompt_name" do
    let(:prompt) { create(:orchestration_prompt, name: "classifier") }
    let(:other_prompt) { create(:orchestration_prompt, name: "summarizer") }

    it "returns experiments matching the prompt name regardless of status" do
      completed = create(:evaluation_experiment, prompt: prompt, status: "completed")
      pending = create(:evaluation_experiment, prompt: prompt, status: "pending")

      expect(described_class.sibling_for_prompt_name("classifier", excluding_id: -1))
        .to contain_exactly(completed, pending)
    end

    it "excludes the given id" do
      excluded = create(:evaluation_experiment, prompt: prompt, status: "completed")
      other = create(:evaluation_experiment, prompt: prompt, status: "completed")

      expect(described_class.sibling_for_prompt_name("classifier", excluding_id: excluded.id))
        .to contain_exactly(other)
    end

    it "excludes experiments for a different prompt name" do
      create(:evaluation_experiment, prompt: other_prompt, status: "completed")

      expect(described_class.sibling_for_prompt_name("classifier", excluding_id: -1)).to be_empty
    end
  end

  describe "AASM state machine" do
    subject(:experiment) { create(:evaluation_experiment, status: "pending") }

    it "starts in the pending state" do
      expect(experiment).to be_pending
    end

    it "transitions pending → running" do
      experiment.start!
      expect(experiment.reload).to be_running
    end

    it "transitions running → completed when all samples are done and the threshold is met" do
      ds = create(:evaluation_dataset_sample)
      experiment = create(:evaluation_experiment, status: "running", pending_samples_count: 0, dataset: ds.dataset,
                                                  dataset_sample_ids: [ ds.id ])
      create(:evaluation_sample, experiment: experiment, dataset_sample: ds)
      experiment.complete!
      expect(experiment.reload).to be_completed
    end

    it "transitions pending → failed" do
      experiment.fail!
      expect(experiment.reload).to be_failed
    end

    it "transitions running → failed" do
      experiment = create(:evaluation_experiment, status: "running")
      experiment.fail!
      expect(experiment.reload).to be_failed
    end

    it "raises on an invalid transition from pending to completed" do
      expect { experiment.complete! }.to raise_error(AASM::InvalidTransition)
    end

    it "raises on completing while samples are still pending" do
      ds = create(:evaluation_dataset_sample)
      experiment = create(:evaluation_experiment, status: "running", pending_samples_count: 1, dataset: ds.dataset,
                                                  dataset_sample_ids: [ ds.id ])
      expect { experiment.complete! }.to raise_error(AASM::InvalidTransition)
    end

    it "raises on completing below the 80% threshold" do
      dss = create_list(:evaluation_dataset_sample, 5, dataset: create(:evaluation_dataset))
      experiment = create(:evaluation_experiment, status: "running", pending_samples_count: 0, dataset: dss.first.dataset,
                                                  dataset_sample_ids: dss.map(&:id))
      create(:evaluation_sample, experiment: experiment, dataset_sample: dss.first)
      expect { experiment.complete! }.to raise_error(AASM::InvalidTransition)
    end

    it "completes at exactly 80%" do
      dss = create_list(:evaluation_dataset_sample, 5, dataset: create(:evaluation_dataset))
      experiment = create(:evaluation_experiment, status: "running", pending_samples_count: 0, dataset: dss.first.dataset,
                                                  dataset_sample_ids: dss.map(&:id))
      dss.first(4).each { |ds| create(:evaluation_sample, experiment: experiment, dataset_sample: ds) }
      experiment.complete!
      expect(experiment.reload).to be_completed
    end

    context "when the dataset changes after the run started" do
      let(:dataset) { create(:evaluation_dataset) }
      let!(:recorded) { create_list(:evaluation_dataset_sample, 5, dataset: dataset) }
      let(:experiment) do
        create(:evaluation_experiment, status: "running", pending_samples_count: 0, dataset: dataset, dataset_sample_ids: recorded.map(&:id))
      end

      before { recorded.first(4).each { |ds| create(:evaluation_sample, experiment: experiment, dataset_sample: ds) } }

      it "judges the threshold against the recorded count, not samples added later" do
        create_list(:evaluation_dataset_sample, 5, dataset: dataset)

        experiment.complete!

        expect(experiment.reload).to be_completed
      end

      it "judges the threshold against the recorded count, not samples retired later" do
        recorded.last.update!(retired_at: Time.current)
        recorded[3].update!(retired_at: Time.current)

        experiment.complete!

        expect(experiment.reload).to be_completed
      end

      it "still fails below 80% of the recorded count when samples were retired later" do
        experiment.samples.first.destroy!
        recorded.first(2).each { |ds| ds.update!(retired_at: Time.current) }

        expect { experiment.complete! }.to raise_error(AASM::InvalidTransition)
      end
    end
  end

  describe "#run_dataset_samples" do
    let(:dataset) { create(:evaluation_dataset) }
    let!(:first) { create(:evaluation_dataset_sample, dataset: dataset) }
    let!(:second) { create(:evaluation_dataset_sample, dataset: dataset) }
    let(:experiment) { create(:evaluation_experiment, dataset: dataset, dataset_sample_ids: [ second.id, first.id ]) }

    it "returns the recorded samples in id order" do
      expect(experiment.run_dataset_samples.to_a).to eq([ first, second ])
    end

    it "keeps samples retired after the run" do
      first.update!(retired_at: Time.current)

      expect(experiment.run_dataset_samples).to include(first)
    end

    it "leaves out samples added after the run" do
      later = create(:evaluation_dataset_sample, dataset: dataset)

      expect(experiment.run_dataset_samples).not_to include(later)
    end

    it "is empty when nothing was recorded" do
      experiment.update!(dataset_sample_ids: [])

      expect(experiment.run_dataset_samples).to be_empty
    end
  end
end

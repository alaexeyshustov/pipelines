require "rails_helper"
require "rake"

# Behaviour is specified in spec/lib/evaluation/tasks_spec.rb; this only covers the task wiring.
RSpec.describe "evaluation dataset file tasks" do # rubocop:disable RSpec/DescribeClass
  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("evaluation:seed_dataset")
    %w[evaluation:import_datasets evaluation:export_dataset].each { |name| Rake::Task[name].reenable }
  end

  it "wires evaluation:import_datasets[path] to Tasks.import_datasets" do
    allow(Evaluation::Tasks).to receive(:import_datasets)

    Rake::Task["evaluation:import_datasets"].invoke("evals/datasets/classify_agent/a.jsonl")

    expect(Evaluation::Tasks).to have_received(:import_datasets).with("evals/datasets/classify_agent/a.jsonl")
  end

  it "passes nil when evaluation:import_datasets has no path" do
    allow(Evaluation::Tasks).to receive(:import_datasets)

    Rake::Task["evaluation:import_datasets"].invoke

    expect(Evaluation::Tasks).to have_received(:import_datasets).with(nil)
  end

  it "wires evaluation:export_dataset[id] to Tasks.export_dataset" do
    allow(Evaluation::Tasks).to receive(:export_dataset)

    Rake::Task["evaluation:export_dataset"].invoke("12")

    expect(Evaluation::Tasks).to have_received(:export_dataset).with("12")
  end
end

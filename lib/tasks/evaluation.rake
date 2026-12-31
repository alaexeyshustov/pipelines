namespace :evaluation do
  desc "Print candidate metrics for an agent without persisting (e.g. rake evaluation:extract_metrics[Orchestration::Agents::EmailsClassifier])"
  task(:extract_metrics, [ :agent_name ] => :environment) { |_, args| Evaluation::Tasks.extract_metrics(args[:agent_name]) }
  desc "Seed an evaluation dataset from historical action runs (e.g. rake evaluation:seed_dataset[Orchestration::Agents::EmailsClassifier,20])"
  task(:seed_dataset, [ :agent_name, :sample_size ] => :environment) { |_, args| Evaluation::Tasks.seed_dataset(args[:agent_name], args[:sample_size]) }
  desc "Print a draft input_schema for an agent without persisting (e.g. rake evaluation:draft_input_schema[Orchestration::Agents::EmailsClassifier])"
  task(:draft_input_schema, [ :agent_name ] => :environment) { |_, args| Evaluation::Tasks.draft_input_schema(args[:agent_name]) }
  desc "Persist extracted metrics for an agent (e.g. rake evaluation:seed_metrics[Orchestration::Agents::EmailsClassifier])"
  task(:seed_metrics, [ :agent_name ] => :environment) { |_, args| Evaluation::Tasks.seed_metrics(args[:agent_name]) }
  desc "List gate cassettes no case references; pass remove to delete them, or check to fail on orphans (e.g. rake evaluation:sweep_gate_cassettes[check])"
  task(:sweep_gate_cassettes, [ :remove ] => :environment) { |_, args| Evaluation::Tasks.sweep_gate_cassettes(remove: args[:remove] == "remove", check: args[:remove] == "check") }
  desc "Import tracked dataset files, all under evals/datasets or one (e.g. rake evaluation:import_datasets[evals/datasets/classify_agent/basics.jsonl])"
  task(:import_datasets, [ :path ] => :environment) { |_, args| Evaluation::Tasks.import_datasets(args[:path]) }
  desc "Export a generated db dataset to a tracked file (e.g. rake evaluation:export_dataset[12])"
  task(:export_dataset, [ :id ] => :environment) { |_, args| Evaluation::Tasks.export_dataset(args[:id]) }
  desc "Print a quality report for a dataset: input validity, duplicates, discrimination (e.g. rake evaluation:dataset_quality[12])"
  task(:dataset_quality, [ :id ] => :environment) { |_, args| Evaluation::Tasks.dataset_quality(args[:id]) }
end

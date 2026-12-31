module Evaluation
  module Tasks
    module_function

    def extract_metrics(agent_name, out: $stdout)
      MetricExtractor.call(required(agent_name, "extract_metrics[AgentName]")).each do |metric|
        out.puts "name: #{metric['name']}", "description: #{metric['description']}", "---"
      end
    end

    def seed_dataset(agent_name, sample_size, out: $stdout)
      agent_name = required(agent_name, "seed_dataset[AgentName,sample_size]")
      raise ArgumentError, "Unknown agent: #{agent_name}" unless Orchestration::Agent.exists?(name: agent_name)

      result = DatasetSeeder.call(agent_name:, sample_size: Integer(sample_size.to_s, 10, exception: false))
      out.puts "Dataset '#{result.agent_name}': #{result.created} created, #{result.skipped} skipped."
    end

    def seed_metrics(agent_name, out: $stdout)
      agent_name = required(agent_name, "seed_metrics[AgentName]")
      result = MetricSeeder.call(agent_name:)
      out.puts "Seeded metrics for #{agent_name}: #{result.created} created, #{result.updated} updated."
    end

    # Prints a draft input_schema as JSON on +out+ and its source on +err+; writes nothing. Infers from the agent's
    # run-derived samples when there are any, else asks the LLM to draft one from the prompt.
    def draft_input_schema(agent_name, out: $stdout, err: $stderr)
      agent_name = required(agent_name, "draft_input_schema[AgentName]")
      raise ArgumentError, "Unknown agent: #{agent_name}" unless Orchestration::Agent.exists?(name: agent_name)

      inputs = run_inputs(agent_name)
      err.puts inputs.empty? ? "Source: LLM draft from the agent prompt" : "Source: inferred from #{inputs.size} run-derived sample(s)"
      out.puts JSON.pretty_generate(inputs.empty? ? SchemaDrafter.call(agent_name) : SchemaInference.call(inputs))
    end

    # Imports tracked dataset files: the one at +path+, or every *.jsonl under +root+. Reports each file, keeps
    # going after a bad one and raises at the end when any failed.
    def import_datasets(path = nil, out: $stdout, root: Rails.root.join("evals/datasets"))
      files = path ? [ Pathname(path).expand_path(Rails.root) ] : dataset_files(root)
      out.puts "No dataset files under #{root}." if files.empty?
      failures = files.filter_map { |file| import_dataset_file(file, root, out) }
      return if failures.empty?

      raise DatasetFile::Error, "#{failures.size} dataset file(s) failed to import:\n#{failures.join("\n")}"
    end

    # Writes dataset +id+ to its tracked file and prints the path. Refusals raise DatasetFile::Error.
    def export_dataset(id, out: $stdout, root: Rails.root.join("evals/datasets"))
      id = required(id, "export_dataset[id]")
      out.puts DatasetFileExporter.call(dataset: Dataset.find(id), root:)
    end

    # Prints the quality report of dataset +id+ as JSON on +out+ and a one-line summary on +err+. Read-only; findings
    # never fail the task.
    def dataset_quality(id, out: $stdout, err: $stderr)
      id = required(id, "dataset_quality[id]")
      report = DatasetQuality.call(dataset: Dataset.find(id), semantic: false)
      out.puts JSON.pretty_generate(report.to_h)
      err.puts quality_summary(report)
    end

    def sweep_gate_cassettes(remove: false, check: false, out: $stdout, dir: Rails.root.join("spec/cassettes/evals"),
                             evaluations: gate_evaluations)
      referenced = evaluations.flat_map(&:cassette_names)
      orphans = CassetteSweep.orphans(dir:, referenced:)
      remove &&= removable?(referenced, out)
      orphans.each do |path|
        out.puts path
        FileUtils.rm_f(path) if remove
      end
      out.puts "#{orphans.size} orphaned cassette(s)#{' removed' if remove}."
      fail_check(orphans.size, referenced) if check
    end

    def quality_summary(report)
      duplicates = report.duplicates
      findings = [ report.validity[:invalid], duplicates[:exact], duplicates[:conflicting], duplicates[:cross_dataset] ].sum { |list| list.to_a.size }
      "Dataset #{report.dataset_id}: #{findings} finding(s), #{report.discrimination[:experiments]} experiment(s), " \
        "#{report.discrimination[:variants]} variant(s)"
    end

    def run_inputs(agent_name)
      samples = DatasetSample.active.where(dataset: Dataset.source_db.where(agent_name:)).where.not(source_run_id: nil)
      samples.order(:id).pluck(:input).compact
    end

    def dataset_files(root)
      return [] unless Pathname(root).directory?

      Pathname(root).glob("**/*.jsonl").sort
    end

    # Returns nil on success, else the failure line.
    def import_dataset_file(file, root, out)
      label = file.to_s.delete_prefix("#{root}/")
      result = DatasetFileImporter.call(path: file, root:)
      out.puts "#{label}: #{result.created} created, #{result.retired} retired, #{result.unretired} unretired"
      nil
    rescue DatasetFile::Error => e
      out.puts "#{label}: FAILED #{e.message}"
      "#{label}: #{e.message}"
    end

    def gate_evaluations
      Rails.root.glob("spec/evals/**/*_evaluation.rb").each { |file| require file.to_s }
      # Skip classes whose constant is gone (e.g. spec doubles removed by stub_const but not yet collected).
      Regression::AgentEvaluation.descendants.select { |klass| klass.dataset? && klass.name&.safe_constantize.equal?(klass) }
    end

    def fail_check(orphan_count, referenced)
      raise "no case is referenced, so every cassette would count as an orphan" if referenced.empty?
      raise "#{orphan_count} orphaned cassette(s); run rake evaluation:sweep_gate_cassettes[remove]" if orphan_count.positive?
    end

    def removable?(referenced, out)
      return true if referenced.any?

      out.puts "Refusing to remove: no case is referenced, so every cassette would count as an orphan."
      false
    end

    def required(value, usage)
      value || raise(ArgumentError, "Usage: rake evaluation:#{usage}")
    end
  end
end

module Evaluation
  # Bodies of the evaluation:* rake tasks (lib/tasks/evaluation.rake). They report on +out+.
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

    # Lists (or with remove: true deletes) gate cassettes no evaluation case names any more.
    # Removal is refused when no case is referenced: that means nothing loaded, not that all are stale.
    def sweep_gate_cassettes(remove: false, out: $stdout, dir: Rails.root.join("spec/cassettes/evals"),
                             evaluations: gate_evaluations)
      referenced = evaluations.flat_map(&:cassette_names)
      orphans = CassetteSweep.orphans(dir:, referenced:)
      remove &&= removable?(referenced, out)
      orphans.each do |path|
        out.puts path
        FileUtils.rm_f(path) if remove
      end
      out.puts "#{orphans.size} orphaned cassette(s)#{' removed' if remove}."
    end

    def gate_evaluations
      Rails.root.glob("spec/evals/**/*_evaluation.rb").each { |file| require file.to_s }
      Regression::AgentEvaluation.descendants.select(&:dataset?)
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

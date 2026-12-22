module Orchestration
  # Merges source_chain oldest-to-newest so a newer run's output overrides an older one under the same key.
  module UpstreamOutputs
    def self.for(source_run)
      return {} unless source_run

      outputs_by_run = ActionRunRepository.completed_outputs_by_run(source_run.source_chain)
      outputs_by_run.each_with_object(Hash.new) { |outputs, merged| merged.merge!(outputs) } # : Hash[String, json_object]
    end
  end
end

module Orchestration
  # The completed outputs a single-step run starts from: those of its source run's chain, oldest to newest, so a
  # newer run's output replaces an older one under the same output key.
  module UpstreamOutputs
    def self.for(source_run)
      return {} unless source_run

      outputs_by_run = ActionRunRepository.completed_outputs_by_run(source_run.source_chain)
      outputs_by_run.each_with_object(Hash.new) { |outputs, merged| merged.merge!(outputs) } # : Hash[String, json_object]
    end
  end
end

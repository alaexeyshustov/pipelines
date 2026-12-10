module Orchestration
  # Pipeline reads for running, importing and exporting pipelines.
  module PipelineRepository
    EXPORT_GRAPH = { steps: { step_actions: { action: :agent } } }.freeze

    # The enabled steps in position order, with their step actions, actions and agents loaded.
    def self.enabled_steps(pipeline) = pipeline.enabled_steps.includes(step_actions: { action: :agent }).to_a

    def self.name_taken?(name) = Pipeline.exists?(name:)

    # Loads the steps, step actions, actions and agents of +pipelines+ that PipelineExporter reads, in a few queries.
    def self.preload_for_export(pipelines)
      ActiveRecord::Associations::Preloader.new(records: pipelines, associations: EXPORT_GRAPH).call
    end
  end
end

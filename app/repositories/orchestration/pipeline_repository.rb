module Orchestration
  # Pipeline reads for running, importing and exporting pipelines.
  module PipelineRepository
    EXPORT_GRAPH = { steps: { step_actions: { action: :agent } } }.freeze

    # The enabled steps in position order, with their step actions, actions and agents loaded.
    def self.enabled_steps(pipeline) = pipeline.enabled_steps.includes(step_actions: { action: :agent }).to_a

    # The step reloaded with its step actions, actions and agents, as enabled_steps loads them.
    def self.step_with_actions(step) = Step.includes(step_actions: { action: :agent }).find(step.id)

    # The pipelines +ref+ names: an all-digit +ref+ is an id first and a name when no pipeline has that id.
    def self.matching(ref)
      by_id = id_ref?(ref) ? Pipeline.where(id: ref.to_i).to_a : [] # : Array[Pipeline]
      by_id.empty? ? Pipeline.where(name: ref).to_a : by_id
    end

    # The steps of +pipeline+ that +ref+ names, by the same rule as matching.
    def self.matching_steps(pipeline, ref)
      by_id = id_ref?(ref) ? pipeline.steps.where(id: ref.to_i).to_a : [] # : Array[Step]
      by_id.empty? ? pipeline.steps.where(name: ref).to_a : by_id
    end

    def self.id_ref?(ref) = ref.match?(/\A\d+\z/)
    private_class_method :id_ref?

    def self.name_taken?(name) = Pipeline.exists?(name:)

    # Loads the steps, step actions, actions and agents of +pipelines+ that PipelineExporter reads, in a few queries.
    def self.preload_for_export(pipelines)
      ActiveRecord::Associations::Preloader.new(records: pipelines, associations: EXPORT_GRAPH).call
    end
  end
end

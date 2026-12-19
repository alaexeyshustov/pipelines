module Evaluation
  class PromptListComponentPreview < ViewComponent::Preview
    def default
      snapshot = Evaluation::Prompt.new(id: 1, name: "ClassifyAgent", version: 1, active: true, created_at: 3.days.ago, metadata: { origin: { kind: "snapshot" } }.to_json)
      fork = Evaluation::Prompt.new(id: 2, name: "ClassifyAgent", version: 2, created_at: 2.days.ago, metadata: { origin: { kind: "fork", source_prompt_id: 1 } }.to_json)
      improved = Evaluation::Prompt.new(id: 3, name: "ClassifyAgent", version: 3, created_at: 1.day.ago, metadata: { origin: { kind: "improver", source_experiment_id: 7 } }.to_json)
      scores = { 1 => Evaluation::PromptScoreQuery::Score.new(experiment_id: 5, score: 0.756) }
      render(Evaluation::PromptListComponent.new(prompts: [ improved, fork, snapshot ], scores: scores))
    end

    def empty
      render(Evaluation::PromptListComponent.new(prompts: [], scores: {}))
    end
  end
end

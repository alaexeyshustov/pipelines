module Evaluation
  # Prompt versions table with origin and score columns, hints above it and an empty state.
  # prompts: loaded Evaluation::Prompt records; scores: Evaluation::PromptScoreQuery's by_prompt.
  # Renders from loaded data only (no per-row queries, so never Prompt#activatable?).
  class PromptListComponent < ViewComponent::Base
    def initialize(prompts:, scores:)
      @prompts = prompts
      @scores = scores
    end

    private

    def versions_by_id
      @versions_by_id ||= @prompts.index_by(&:id)
    end

    def active_badge(prompt)
      return "" unless prompt.active?

      tag.span("Active", class: "inline-flex items-center rounded-full bg-green-100 px-2 py-0.5 text-xs font-medium text-green-800")
    end

    def origin_cell(prompt)
      origin = prompt.origin
      case origin&.kind
      when "snapshot" then "Snapshot"
      when "fork" then fork_label(origin)
      when "improver" then improver_label(origin)
      else "—"
      end
    end

    def fork_label(origin)
      source = versions_by_id[origin.source_prompt_id]
      source ? "Fork of #{source.label}" : "Fork"
    end

    def improver_label(origin)
      experiment_id = origin.source_experiment_id
      return "Improved" unless experiment_id

      link_to("Improved from experiment ##{experiment_id}", evaluation_experiment_path(experiment_id), class: "text-blue-600 hover:underline")
    end

    def score_cell(prompt)
      score = @scores[prompt.id]
      return "—" unless score&.score

      link_to(ScoreFormatter.percent(score.score, digits: 1), evaluation_experiment_path(score.experiment_id), class: "text-blue-600 hover:underline")
    end

    def activation_toggle(prompt)
      if prompt.active?
        { label: "Deactivate", url: deactivate_evaluation_prompt_path(prompt), method: :post, variant: :danger }
      else
        { label: "Activate", url: activate_evaluation_prompt_path(prompt), method: :post, variant: :primary }
      end
    end

    def row_actions(prompt)
      [ { label: "Diff", url: evaluation_prompt_diff_path(prompt), variant: :primary }, activation_toggle(prompt) ]
    end

    def checkbox(prompt)
      tag.input(type: :checkbox, value: prompt.id,
                data: { prompt_compare_target: "checkbox", action: "change->prompt-compare#toggle" },
                class: "rounded border-gray-300 text-blue-600")
    end
  end
end

module Evaluation
  class PromptScoreQuery
    Score = Data.define(:experiment_id, :score)
    Result = Data.define(:by_prompt)

    def self.call(prompt_ids:)
      new(prompt_ids:).call
    end

    def initialize(prompt_ids:)
      @prompt_ids = prompt_ids
    end

    def call
      latest = latest_experiment_ids
      return Result.new(by_prompt: {}) if latest.empty?

      Result.new(by_prompt: scores_for(latest))
    end

    private

    def scores_for(latest)
      averages = EvaluationResult.per_metric_averages_by_experiment(latest.values)
      names = Prompt.where(id: latest.keys).pluck(:id, :name).to_h
      metrics = metrics_by_agent(names.values.uniq)

      latest.to_h { |prompt_id, experiment_id| [ prompt_id, score_for(experiment_id, averages, metrics[names[prompt_id]] || []) ] }
    end

    # Include inactive metrics to match the overall grade shown on the experiment page.
    def metrics_by_agent(agent_names)
      Metric.for_agent(agent_names).order(:name).to_a.group_by(&:agent_name) # : Hash[String?, Array[Metric]]
    end

    def latest_experiment_ids
      return {} if @prompt_ids.empty?

      Experiment.where(prompt_id: @prompt_ids, status: "completed").group(:prompt_id).maximum(:id) # : Hash[Integer, Integer]
    end

    def score_for(experiment_id, averages, metrics)
      scores = averages.fetch(experiment_id) { {} } # : Hash[String, Float?]
      Score.new(experiment_id:, score: WeightedGrade.call(scores:, metrics:))
    end
  end
end

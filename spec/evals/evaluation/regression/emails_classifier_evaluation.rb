require_relative "../../support/agent_evaluation"

module Evaluation
  module Regression
    class EmailsClassifierEvaluation < AgentEvaluation
      agent Orchestration::Agents::EmailsClassifier

      golden_file "evals/datasets/emails_classifier/golden.jsonl"

      evaluation :covers_every_email,
                 "Every email id from the input appears exactly once in the output results.", minimum: 0.8
      evaluation :tags_fit_subject,
                 "Each email has short, lowercase tags that describe its subject; job-related emails get " \
                 "job-related tags (for example job, application, interview, offer).", minimum: 0.7
    end
  end
end

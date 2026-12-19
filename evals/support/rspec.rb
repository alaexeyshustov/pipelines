require_relative "step_evaluation"

module Evals
  module Support
    class << self
      attr_writer :runs_root

      # Where run folders are written; specs point it at a tmp dir.
      def runs_root = @runs_root || Rails.root.join("evals/runs")
    end

    # Defines one example per case. +evaluates+ would fail the :measured trials these cases produce
    # (a criterion without a minimum), so this passes on :passed and :measured.
    # Writes evals/runs/<case>/<UTC timestamp>/report.json and artifact.json (gitignored).
    module StepExamples
      OK = %i[passed measured].freeze

      def evaluates_step(klass, **metadata)
        klass.cases.each do |test_case|
          it("#{klass.name}: #{test_case.name}", **metadata) do
            report = Evals::Support::StepExamples.run(klass, test_case)
            failed = report.reject { Evals::Support::StepExamples::OK.include?(_1.status) }
            expect(failed).to be_empty, report.to_s
          end
        end
      end

      def self.run(klass, test_case)
        dir = Evals::Support.runs_root.join(test_case.name, Time.now.utc.strftime("%Y%m%dT%H%M%SZ"))
        dir.mkpath
        report = klass.run(dataset: [ test_case ]) { dir.join("artifact.json").write(artifact(_1)) }
        report.save(dir.join("report.json"))
        report
      end

      def self.artifact(trial)
        result = trial.result
        JSON.pretty_generate({ result: result&.to_h, cost: result&.cost, duration: trial.duration,
                               task_cost: trial.task_cost.to_h, evaluator_cost: trial.evaluator_cost.to_h,
                               tokens: trial.tokens.to_h }.as_json)
      end
    end
  end
end

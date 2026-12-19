# Shared base for the regression gate (native RubyLLM::Evaluation, see docs/evals.md#regression-gate).
#
# Each subclass pins one code-defined agent (Orchestration::Agents::*) to a handful of golden cases.
# Decisions:
# - Cases are Evaluation::DatasetCases of in-memory DatasetSample rows (no DB state is needed to
#   load them), so the gate and the experiments share one case shape.
# - The agent runs tool-free (with_tools(nil)): golden cases must be answerable from the input, and the
#   gate can never mutate data or touch Gmail (same guarantee as the sampler's write-tool blocking).
# - The agent's own time is recorded per case (agent_durations, perform only: the judge is not timed) and
#   printed with its cost and tokens by .report_line. Plain numbers for the run log: nothing asserts on them.
# - One VCR cassette per case, named evals/<agent>/<content key>-<model> (content key: Evaluation::ContentKey
#   of the input and expected calls). Recorded once, matched on method, URI and body: a prompt or judge-model
#   change keeps the name and fails loudly on a body mismatch; delete spec/cassettes/evals/<agent>/ and re-record.
#   A failed case does not leave a cassette (record_on_error: false, discard_failed_cassette!).
#   Orphans are listed by rake evaluation:sweep_gate_cassettes.
# - Grading uses a native RubyLLM::Judge on the judgment model (LlmModels.judge) with declared
#   criteria, each with a `minimum:` so a case passes only when every criterion clears its threshold.
module Evaluation
  module Regression
    class GoldenJudge < RubyLLM::Judge
      model { LlmModels.judge }
    end

    class AgentEvaluation < RubyLLM::Evaluation
      evaluator GoldenJudge

      CASSETTE_OPTIONS = { record: :once, match_requests_on: %i[method uri body], record_on_error: false }.freeze

      class << self
        attr_reader :agent_class

        def agent(klass)
          @agent_class = klass
        end

        # golden: Array of { input:, expected_tool_calls: (optional) }; ids are positional (1-based).
        def golden(entries)
          dataset do
            entries.each_with_index.map do |entry, index|
              sample = Evaluation::DatasetSample.new(
                id: index + 1, input: entry.fetch(:input), expected_tool_calls: entry[:expected_tool_calls]
              )
              Evaluation::DatasetCases.for_sample(sample)
            end
          end
        end

        def dataset?
          !dataset.nil?
        end

        # Stops VCR saving the current cassette; call it when a case failed so a bad first recording is not kept.
        def discard_failed_cassette!
          VCR.current_cassette&.run_failed!
        end

        # Seconds agent.ask took, by case input. Filled by #perform; each evaluation class has its own.
        def agent_durations
          @agent_durations ||= {}
        end

        # One line per case: the agent's cost, non-cached tokens and time (seconds: nil prints a dash).
        def report_line(name:, agent:, seconds:)
          formatter = ::Evaluation::ScoreFormatter
          tokens = agent.tokens
          time = seconds && formatter.latency(seconds * 1000)
          "#{name}: agent cost #{formatter.cost(agent.cost.total)}, " \
            "#{formatter.tokens(tokens.input)} in / #{formatter.tokens(tokens.output)} out, " \
            "time #{time || formatter::PLACEHOLDER}"
        end

        def cassette_name(test_case)
          key = Evaluation::ContentKey.call(input: test_case.inputs,
                                            expected_tool_calls: test_case.metadata[:expected_tool_calls])
          model = agent_class.model[:model].to_s.gsub(/[^A-Za-z0-9._-]/, "_")
          "evals/#{agent_class.name.demodulize.underscore}/#{key}-#{model}"
        end

        def cassette_names
          cases.map { |test_case| cassette_name(test_case) }
        end

        def build_agent
          klass = agent_class or raise ArgumentError, "#{name}: declare agent"
          klass.new.with_tools(nil)
        end
      end

      def perform(input)
        agent = self.class.build_agent
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        agent.ask(JSON.generate(input))
        self.class.agent_durations[input] = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        agent
      end
    end
  end
end

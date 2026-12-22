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

        def discard_failed_cassette!
          VCR.current_cassette&.run_failed!
        end

        def agent_durations
          @agent_durations ||= {}
        end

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

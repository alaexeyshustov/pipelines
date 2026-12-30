module Evaluation
  module Regression
    class GoldenJudge < RubyLLM::Judge
      model { LlmModels.judge }
    end

    class AgentEvaluation < RubyLLM::Evaluation
      evaluator GoldenJudge

      class << self
        attr_reader :agent_class

        def agent(klass)
          @agent_class = klass
        end

        # Cases come from a tracked dataset file (path relative to Rails.root); read lazily, when cases are built.
        def golden_file(path)
          dataset do
            parsed = Evaluation::DatasetFile.parse(read_golden_file(path))
            check_golden_agent(parsed.header["agent_name"], path)
            parsed.samples.each_with_index.map do |sample, index|
              Evaluation::DatasetCases.case_for(
                id: index + 1, input: sample["input"], expected_tool_calls: sample["expected_tool_calls"]
              )
            end
          end
        end

        # CI replays committed cassettes only; locally a missing cassette is recorded.
        def cassette_options
          { record: ENV["CI"] ? :none : :once, match_requests_on: %i[method uri body], record_on_error: false }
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

        def read_golden_file(path)
          file = Rails.root.join(path)
          raise Evaluation::DatasetFile::Error, "golden file not found: #{path}" unless file.file?

          file.read
        end

        def check_golden_agent(header_agent, path)
          return if header_agent == agent_class&.name

          raise Evaluation::DatasetFile::Error,
                "#{path}: header agent #{header_agent.inspect} differs from agent class #{agent_class&.name.inspect}"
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

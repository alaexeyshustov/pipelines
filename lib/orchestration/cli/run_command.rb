module Orchestration
  module Cli
    # `bin/pipeline run`: starts a pipeline run from the terminal and returns the process exit code.
    #
    #   0 started (completed, with --inline)   1 the inline run failed   2 usage or invalid input
    #   3 pipeline or step not found or ambiguous   4 refused (disabled, run in progress, step not startable, busy)
    #   130 aborted at a prompt
    #
    # Results go to +output+; prompts and errors go to +error+.
    class RunCommand
      EXIT_FAILED = 1
      EXIT_USAGE = 2
      EXIT_NOT_FOUND = 3
      EXIT_REFUSED = 4
      EXIT_ABORTED = 130

      # A problem that ends the command with +code+.
      Stop = Data.define(:code, :message)

      def initialize(input:, output:, error:, interactive:)
        @prompter = InputPrompter.new(input:, output: error)
        @output = output
        @error = error
        @interactive = interactive
      end

      def call(pipeline:, step:, inputs:, inline:)
        outcome = start(pipeline, step, inputs, inline)
        return outcome unless outcome.is_a?(Stop)

        @error.puts(outcome.code == EXIT_ABORTED ? outcome.message : "ERROR: #{outcome.message}")
        outcome.code
      end

      private

      # => the exit code, or the Stop that explains why there is none yet.
      def start(pipeline_ref, step_ref, inputs, inline)
        ref = pipeline_ref.to_s.strip
        return Stop.new(EXIT_USAGE, "--pipeline is required") if ref.empty?

        pipeline = find_pipeline(ref)
        return pipeline if pipeline.is_a?(Stop)

        step = find_step(pipeline, step_ref)
        return step if step.is_a?(Stop)

        raw = prepare_input(pipeline, step, inputs)
        return raw if raw.is_a?(Stop)

        launch(pipeline, step, raw, inline)
      end

      def find_pipeline(ref)
        found = PipelineRepository.matching(ref)
        return Stop.new(EXIT_NOT_FOUND, "no pipeline matches '#{ref}'") if found.empty?
        return found.first if found.one?

        Stop.new(EXIT_NOT_FOUND, "'#{ref}' matches several pipelines (ids #{found.map(&:id).join(', ')}); pass an id")
      end

      def find_step(pipeline, ref)
        return nil if ref.nil?

        found = PipelineRepository.matching_steps(pipeline, ref)
        return Stop.new(EXIT_NOT_FOUND, "no step of '#{pipeline.name}' matches '#{ref}'") if found.empty?
        return found.first if found.one?

        Stop.new(EXIT_NOT_FOUND, "'#{ref}' matches several steps (ids #{found.map(&:id).join(', ')}); pass an id")
      end

      # The raw input of the run: the given key=value pairs plus the answers of the prompts. Everything that can refuse
      # the run is checked before the first prompt.
      def prepare_input(pipeline, step, inputs)
        pairs, problem = KeyValueArgs.parse(inputs)
        return Stop.new(EXIT_USAGE, problem.to_s) unless pairs

        stop = refusal_before_input(pipeline, step, pairs)
        return stop if stop
        return pairs unless pipeline.asks_initial_input?(step)

        complete(InitialInputCoercer.new(pipeline.initial_input_schema || {}), pairs)
      end

      def refusal_before_input(pipeline, step, pairs)
        disabled_or_busy(pipeline, step) || unexpected_input(pipeline, step, pairs) || not_startable(pipeline, step)
      end

      def disabled_or_busy(pipeline, step)
        message = if !pipeline.enabled? then "pipeline '#{pipeline.name}' is disabled"
        elsif pipeline.run_in_progress? then "pipeline '#{pipeline.name}' already has a run in progress"
        elsif step && !step.enabled? then "step '#{step.name}' is disabled"
        end
        Stop.new(EXIT_REFUSED, message) if message
      end

      def unexpected_input(pipeline, step, pairs)
        return if pairs.empty? || pipeline.asks_initial_input?(step)

        Stop.new(EXIT_USAGE, "this #{step ? 'step' : 'pipeline'} takes no input")
      end

      def not_startable(pipeline, step)
        return if step.nil? || pipeline.startable_step?(step)

        Stop.new(EXIT_REFUSED, "step '#{step.name}' cannot start yet; run the previous step first")
      end

      def complete(coercer, pairs)
        problems = coercer.coerce(pairs).errors
        return Stop.new(EXIT_USAGE, problems.join("\n")) if problems.any?

        missing = coercer.missing_required(pairs)
        return pairs if missing.empty?
        return Stop.new(EXIT_USAGE, missing_message(coercer, missing)) unless @interactive

        ask(coercer, missing, pairs)
      end

      # An abort here means no run exists yet; an Interrupt later (an inline run) is not caught.
      def ask(coercer, missing, pairs)
        missing.each_with_object(pairs) { |name, raw| raw[name] = @prompter.ask(coercer.field(name)) }
      rescue InputPrompter::Aborted, Interrupt
        Stop.new(EXIT_ABORTED, "Aborted.")
      end

      def missing_message(coercer, missing)
        lines = missing.map { |name| "  #{coercer.field(name).usage}" }
        "missing required input; pass them as key=value:\n#{lines.join("\n")}"
      end

      def launch(pipeline, step, raw, inline)
        result = StartPipelineRun.call(pipeline:, input: raw, target_step: step, enqueue: !inline)
        error = result.error
        return Stop.new(EXIT_REFUSED, error.messages.join("\n")) if error
        return finish_enqueued(result.pipeline_run) unless inline

        run_inline(result.pipeline_run)
      end

      def finish_enqueued(run)
        @output.puts("Run ##{run&.id} enqueued (needs bin/jobs)")
        0
      end

      def run_inline(run)
        return Stop.new(EXIT_REFUSED, "run could not be created") unless run

        PipelineRunner.new(run).run
        report(PipelineRunRepository.reload(run))
      rescue PipelineRunner::Busy, PipelineRunner::Superseded => e
        Stop.new(EXIT_REFUSED, e.message)
      end

      def report(run)
        @output.puts("Run ##{run.id} #{run.status}")
        return 0 if run.status == "completed"

        @output.puts(run.error.to_s) if run.error.present?
        EXIT_FAILED
      end
    end
  end
end

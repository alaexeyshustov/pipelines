module Orchestration
  # Creates a manual PipelineRun (the run dialog, `bin/pipeline run`) and, unless +enqueue+ is false, hands it to
  # PipelineRunJob. A refusal comes back as a Refused error carrying the form's messages, and nothing is enqueued.
  class StartPipelineRun
    Result = Data.define(:pipeline_run, :error) { include ServiceResult }

    class Refused < StandardError
      attr_reader :messages

      def initialize(messages)
        @messages = messages
        super(messages.to_sentence)
      end
    end

    def self.call(pipeline:, input:, target_step: nil, enqueue: true) = new(pipeline:, input:, target_step:).call(enqueue:)

    def initialize(pipeline:, input:, target_step: nil)
      @form = PipelineRunForm.new(pipeline:, initial_input: input, target_step:)
    end

    def call(enqueue: true)
      return Result.new(pipeline_run: nil, error: Refused.new(messages)) unless @form.save

      run = @form.pipeline_run
      PipelineRunJob.perform_later(run.id) if run && enqueue
      Result.new(pipeline_run: run, error: nil)
    end

    private

    def messages
      @form.errors.full_messages.presence || [ "Failed to trigger pipeline run." ]
    end
  end
end

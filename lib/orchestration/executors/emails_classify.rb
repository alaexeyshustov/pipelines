module Orchestration
  module Executors
    class EmailsClassify
      include Orchestration::Executable
      include ClassifyRecords

      input_schema(email_ids: PerRecord::ID_LIST)
      output_schema(**ClassifyRecords::CLASSIFY_OUTPUT)

      def self.call(email_ids:, **_kwargs)
        new(email_ids:).execute
      end

      def initialize(email_ids:, **_kwargs)
        @email_ids = email_ids
      end

      def execute
        classify(EmailRepository, @email_ids)
      end
    end
  end
end

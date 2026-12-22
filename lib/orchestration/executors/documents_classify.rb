module Orchestration
  module Executors
    class DocumentsClassify
      include Orchestration::Executable
      include ClassifyRecords

      input_schema(document_ids: PerRecord::ID_LIST)
      output_schema(**ClassifyRecords::CLASSIFY_OUTPUT)

      def self.call(document_ids:, **_kwargs)
        new(document_ids:).execute
      end

      def initialize(document_ids:, **_kwargs)
        @document_ids = document_ids
      end

      def execute
        classify(DocumentRepository, @document_ids)
      end
    end
  end
end

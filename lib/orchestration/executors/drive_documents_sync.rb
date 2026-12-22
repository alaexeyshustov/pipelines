module Orchestration
  module Executors
    # Runs inline so the step run records the outcome.
    class DriveDocumentsSync
      include Orchestration::Executable

      def self.call(**_kwargs)
        Document::SyncDriveJob.perform_now
      end
    end
  end
end

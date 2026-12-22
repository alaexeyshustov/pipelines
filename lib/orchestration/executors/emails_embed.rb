module Orchestration
  module Executors
    class EmailsEmbed
      include Orchestration::Executable
      include PerRecord

      input_schema(email_ids: PerRecord::ID_LIST)
      output_schema(embedded: PerRecord::ID_LIST, skipped: PerRecord::ID_LIST, failed: PerRecord::FAILED_LIST)

      def self.call(email_ids:, **_kwargs)
        new(email_ids:).execute
      end

      def initialize(email_ids:, **_kwargs)
        @email_ids = email_ids
      end

      def execute
        embedded = Array.new # : Array[Integer]
        failed = Array.new # : Array[json_object]
        skipped = EmailRepository.untagged_ids(@email_ids)
        each_record(EmailRepository.unembedded_tagged_among(@email_ids), @email_ids, failed) do |email|
          (Embeddings::Embed.call([ email ]).embedded.positive? ? embedded : skipped) << email.id
        end
        { "embedded" => embedded, "skipped" => skipped, "failed" => failed }
      end
    end
  end
end

module Emails
  module Adapters
    class ImapInboxReader
      MAILBOX = "INBOX".freeze

      Status = Data.define(:uid_validity, :last_uid)

      def self.split_message_id(message_id)
        validity, uid = message_id.to_s.split(":", 2)
        uid ? [ validity.to_i, uid.to_i ] : [ nil, validity.to_i ]
      end

      def initialize(session)
        @session = session
        @text_fetcher = ImapTextFetcher.new(session)
      end

      def uid_validity
        @session.with_lock { @session.uid_validity(MAILBOX) }
      end

      # UIDVALIDITY and the highest UID from a single STATUS call, so they describe the same moment.
      def status
        data = @session.with_lock { @session.imap.status(MAILBOX, [ "UIDVALIDITY", "UIDNEXT" ]) }
        Status.new(uid_validity: data.fetch("UIDVALIDITY").to_i, last_uid: data.fetch("UIDNEXT").to_i - 1)
      end

      # `UID n:*` always matches the last message even when it is older than n, so UIDs <= +last_uid+ are dropped.
      def uids_after(last_uid)
        search([ "UID", "#{last_uid + 1}:*" ]).select { |uid| uid > last_uid }
      end

      # IMAP search has day granularity only.
      def uids_since(from, before: nil)
        search(ImapSearchCriteria.new(after_date: from.to_date, before_date: before&.to_date).build)
      end

      def mail(uid)
        @text_fetcher.mail(uid, mailbox: MAILBOX)
      end

      private

      def search(criteria)
        @session.with_lock do
          @session.ensure_mailbox(MAILBOX)
          @session.imap.uid_search(criteria).sort
        end
      end
    end
  end
end

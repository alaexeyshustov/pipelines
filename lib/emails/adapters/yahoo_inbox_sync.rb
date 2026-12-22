module Emails
  module Adapters
    module YahooInboxSync
      def account
        @account
      end

      def inbox_uid_validity
        @inbox.uid_validity
      end

      def inbox_status
        @inbox.status
      end

      def inbox_uids_after(last_uid)
        @inbox.uids_after(last_uid)
      end

      def inbox_uids_since(from, before: nil)
        @inbox.uids_since(from, before:)
      end

      def fetch_message(message_id)
        validity, uid = ImapInboxReader.split_message_id(message_id)
        mail = @inbox.mail(uid) || raise("Message not found: #{message_id}")

        YahooFullMessage.new(validity || inbox_uid_validity, uid, mail).to_h
      end
    end
  end
end

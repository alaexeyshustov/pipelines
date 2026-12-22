module Emails
  module Adapters
    class YahooFullMessage
      def initialize(uid_validity, uid, mail)
        @uid_validity = uid_validity
        @uid = uid
        @mail = mail
        @parsed = YahooMessageParser.new(uid, mail, "INBOX").to_h
        @bodies = ImapBodyParser.new(mail)
      end

      def to_h
        {
          id: "#{@uid_validity}:#{@uid}", provider: "yahoo", subject: @parsed[:subject], from: @parsed[:from],
          to: @parsed[:to], date: date, body: @bodies.body, html_body: @bodies.html, source_url: nil,
          thread_id: nil, labels: @parsed[:labels]
        }
      end

      private

      def date
        parsed = @mail.date
        raise ArgumentError, "Message #{@uid} has no usable date" unless parsed

        parsed.to_time.utc
      end
    end
  end
end

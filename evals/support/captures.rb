module Evals
  module Support
    # Payloads of the +name+ notifications fired while the block runs. Returns [block value, payloads],
    # so calls made outside the block (grading) are not captured.
    module Captures
      def self.events(name, &)
        payloads = []
        value = ActiveSupport::Notifications.subscribed(->(*args) { payloads << args.last }, name, &)
        [ value, payloads ]
      end
    end
  end
end

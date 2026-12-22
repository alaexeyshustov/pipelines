module Emails
  # A provider's credentials are missing (the Google OAuth client or token, Yahoo username/password), so it cannot be used at
  # all. Callers such as the scheduled inbox sync treat it as "skipped", not as a failure.
  class NotConfigured < StandardError; end
end

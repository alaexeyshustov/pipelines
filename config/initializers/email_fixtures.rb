# Playwright e2e runs set EMAIL_FIXTURES to a JSON mailbox path to stub real mailboxes.
if (path = ENV["EMAIL_FIXTURES"].presence) && !Rails.env.production?
  Rails.application.config.after_initialize { Emails.use_fixtures(path) }
end

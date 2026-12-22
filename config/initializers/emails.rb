# lib/emails is infra and cannot reference app/repositories, so the Google token store is injected here (ADR 0022).
Rails.application.config.to_prepare do
  Emails::GmailAuth.token_store = GoogleOauthTokenRepository
end

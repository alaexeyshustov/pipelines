# The token store googleauth's UserAuthorizer expects (load, store, delete), injected into Emails::GmailAuth from
# config/initializers/emails.rb (ADR 0022). It serves that infra port, not orchestration, so it returns the token JSON
# string rather than a record. Writes are an atomic upsert: concurrent refreshes leave one row, and the last write wins.
module GoogleOauthTokenRepository
  # The token JSON stored under +key+, or nil. A token that cannot be decrypted (missing or rotated encryption key)
  # counts as not configured; the message names the key and the error class, never the value.
  def self.load(key)
    GoogleOauthToken.find_by(key: key)&.token
  rescue ActiveRecord::Encryption::Errors::Configuration, ActiveRecord::Encryption::Errors::Decryption => e
    raise Emails::NotConfigured, "Stored Google token for #{key} cannot be decrypted (#{e.class})"
  end

  def self.store(key, token)
    GoogleOauthToken.upsert({ key: key, token: token }, unique_by: :key)
  end

  def self.delete(key)
    GoogleOauthToken.where(key: key).delete_all
  end
end

class EmailConnector < ApplicationRecord
  # Gmail keeps no DB keys: its OAuth client comes from GMAIL_API_* and its token is a GoogleOauthToken.
  ALLOWED_CONFIGURATION = {
    Emails::GMAIL => [], #: Array[String]
    Emails::YAHOO => %w[username password]
  }.freeze

  serialize :configuration, type: Hash, coder: JSON
  encrypts :configuration

  before_validation :normalize_configuration

  validates :name, presence: true
  validates :provider, presence: true, inclusion: { in: Emails::PROVIDER_NAMES }
  validate :password_has_username

  private

  def normalize_configuration
    submitted = configuration.to_h.deep_stringify_keys
    submitted.delete("password") if submitted["password"].blank?

    self.configuration = stored_configuration.merge(submitted).slice(*ALLOWED_CONFIGURATION.fetch(provider, [])).compact_blank
  end

  def password_has_username
    return unless configuration.key?("password") && configuration["username"].blank?

    errors.add(:configuration, "needs a Yahoo email to go with the stored app password")
  end

  def stored_configuration
    return {} if new_record? || provider_changed?

    configuration_in_database.to_h.deep_stringify_keys
  end
end

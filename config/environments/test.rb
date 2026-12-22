Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = ENV["CI"].present?
  config.public_file_server.headers = { "cache-control" => "public, max-age=3600" }
  config.consider_all_requests_local = true
  config.cache_store = :null_store

  # The login rate limit counts attempts in the controller cache store, which must really store in test.
  # Rails.cache stays a null store; the specs clear this one before each request or system example.
  config.action_controller.cache_store = :memory_store

  config.action_dispatch.show_exceptions = :rescuable
  config.action_controller.allow_forgery_protection = false
  config.active_support.deprecation = :stderr

  # Avoid writing ~48 MB of debug SQL/request logs per RSpec run (especially slow on container bind mounts).
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "warn")

  config.action_controller.raise_on_missing_callback_actions = true

  # Playwright e2e (E2E=1, playwright.config.ts) runs the jobs it triggers, e.g. a pipeline run from the UI.
  config.active_job.queue_adapter = ENV["E2E"].present? ? :async : :test

  # Fixed, non-secret Active Record Encryption keys so specs never need the master key.
  config.active_record.encryption.primary_key = "test-primary-key-0123456789abcdef"
  config.active_record.encryption.deterministic_key = "test-deterministic-key-0123456789ab"
  config.active_record.encryption.key_derivation_salt = "test-key-derivation-salt-0123456789"
end

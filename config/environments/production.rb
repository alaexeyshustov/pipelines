require "active_support/core_ext/integer/time"

Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.action_controller.perform_caching = true
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  config.assume_ssl = true
  config.force_ssl = true

  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")
  config.silence_healthcheck_path = "/up"

  config.active_support.report_deprecations = false
  config.i18n.fallbacks = true
  config.active_record.dump_schema_after_migration = false
  config.active_record.attributes_for_inspect = [ :id ]

  # APP_HOST is a comma-separated list of the hostnames the app is served on. It is not required at boot,
  # so `assets:precompile` (which runs without env) works; while it is unset every host is allowed.
  # TODO(GH #213): once the app is deployed, require APP_HOST when the server boots (SEC-13, GH #240).
  app_hosts = ENV.fetch("APP_HOST", "").split(",").map(&:strip).compact_blank
  config.hosts.concat(app_hosts) if app_hosts.any?

  config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end

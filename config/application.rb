require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_mailer/railtie"
require "action_view/railtie"

Bundler.require(*Rails.groups)

module ApplicationPipeline
  class Application < Rails::Application
    config.load_defaults 8.1

    config.autoload_lib(ignore: %w[assets tasks rubocop])

    config.generators.system_tests = nil

    # Use SQL schema format so FTS5 virtual tables and triggers are preserved correctly.
    config.active_record.schema_format = :sql

    # turbo-rails' native-app routes (/recede_historical_location etc.) are drawn on ActionController::Base,
    # outside the login. The app is not a native app, so leave them out (GH #255).
    config.turbo.draw_routes = false

    config.active_job.queue_adapter = :solid_queue
    config.solid_queue.connects_to = { database: { writing: :queue } }
    # Required for fiber-based job execution: each fiber gets its own isolated state
    # instead of the default thread-scoped state.
    config.active_support.isolation_level = :fiber

    config.autoload_paths += %w[pipeline tools forms].map { |d| Rails.root.join("app", d).to_s }

    # Vendored ViewPrimitives components: lib/view_primitives/ui/*.rb are UI::*, so this dir is its own root.
    config.eager_load_paths << Rails.root.join("lib/view_primitives").to_s
  end
end

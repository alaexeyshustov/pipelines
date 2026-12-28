source "https://rubygems.org"

gem "rails", "~> 8.1.4"
gem "sqlite3", ">= 2.1"
gem "sqlite-vec"
gem "neighbor"

gem "aasm", "~> 6.0"
gem "view_component", "~> 4.25"

gem "ruby_llm", "~> 2.2.3"
gem "schematist"
gem "ruby_llm-monitoring"

gem "google-apis-gmail_v1"
gem "googleauth"
# representable (via google-apis-core) requires multi_json without declaring it; googleauth >= 1.17 no longer pulls it in
gem "multi_json"
gem "pstore"
gem "net-imap", "~> 0.4"
gem "mail", "~> 2.8"
gem "nokogiri"

# require: false prevents the railtie from loading — Ruby 4.0 constant lookup incompatibility
gem "falcon", require: false

gem "pagy"
gem "diffy"
gem "csv"

gem "propshaft"
gem "jsbundling-rails"
gem "tailwindcss-rails"
gem "turbo-rails"
gem "stimulus-rails"

gem "async"
gem "fugit"
gem "solid_queue"
gem "mission_control-jobs"
gem "dotenv-rails"
gem "dry-cli"

gem "opentelemetry-sdk"
gem "opentelemetry-exporter-otlp"
gem "opentelemetry-instrumentation-rack"
gem "opentelemetry-instrumentation-action_pack"
gem "opentelemetry-instrumentation-active_job"
gem "opentelemetry-instrumentation-faraday"

gem "bcrypt", "~> 3.1"

group :development, :test do
  gem "simplecov", require: false
  gem "reline"
  gem "pry"
  gem "pry-nav"
  gem "archspec", "~> 1.3", require: false
end

group :development do
  gem "brakeman", require: false
  gem "bundler-audit", require: false
  gem "mutant", require: false
  gem "mutant-rspec", require: false
  # parser 3.x does not yet support Ruby 4.0 — emits a parser/current warning on every mutant run.
  # Upgrade to 4.x once upstream releases Ruby 4.0 support:
  # https://github.com/whitequark/parser#compatibility-with-ruby-mri
  gem "parser", "~> 3.3", require: false
  gem "rubycritic", require: false
  gem "rubocop", require: false
  gem "rubocop-rails-omakase", require: false
  gem "rubocop-rspec", require: false
  gem "rubocop-rspec_rails", require: false
  gem "rubocop-on-rbs", "~> 2.2", require: false
  gem "steep", "~> 2.2", require: false
  gem "rbs_rails", "~> 0.13.1"
  # 0.x is an evaluation trial upstream; pin exactly and regenerate .rigor-baseline.yml on bump (GH #171).
  # Pinned to a git ref until a RubyGems release ships with prism 2.x support (< 3.0).
  gem "rigortype", github: "rigortype/rigor", ref: "cc3c84a8c9317a15299d80fd37e4da76580cc72c", require: false
  # Temporarily disabled: ruby-lsp still requires prism < 2.0, conflicting with archspec ~> 1.3 (prism ~> 2.0).
  # gem "ruby-lsp"
end

group :test do
  gem "rspec-rails"
  gem "factory_bot_rails"
  gem "prosopite"
  gem "vcr"
  gem "webmock"
  gem "capybara", "~> 3.40"
  gem "cuprite", "~> 0.21"
  # Capybara.server (spec/support/capybara.rb); ferrum 0.21 no longer pulls it in.
  gem "webrick"
end

gem "view_primitives", "= 0.2.4"

gem "tailwind_merge", "~> 1.5"

gem "rubyzip", "~> 3.7"

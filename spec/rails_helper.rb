# This file is copied to spec/ when you run 'rails generate rspec:install'
if ENV['COVERAGE']
  require 'simplecov'
  SimpleCov.start 'rails' do
    minimum_coverage 90
    skip '/spec/'
    skip '/config/'
    skip '/db/'
    skip '/vendor/'
    skip '/lib/pipeline/'
    skip '/app/schemas/'
    skip '/lib/pipeline.rb'
    skip '/lib/view_primitives/' # vendored gem components, also excluded from RuboCop and Steep
  end
end

require 'spec_helper'
ENV['RAILS_ENV'] ||= 'test'
# Sandbox containers export proxy env vars for the egress gateway. Ruby's URI#find_proxy runs
# IPSocket.getaddress on every Faraday request before WebMock intercepts it, which stalls on DNS
# timeouts when external DNS is blocked. Live evals (EVALS=1) still need the proxy.
unless ENV['EVALS'] == '1'
  %w[HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy].each { |var| ENV.delete(var) }
end
# LLM_TEST_BACKEND=ollama: point LlmModels at the local model before agent classes read it.
require_relative 'support/llm_test_backend'
LlmTestBackend.route_models!
require_relative '../config/environment'
# Prevent database truncation if the environment is production
abort("The Rails environment is running in production mode!") if Rails.env.production?
# Uncomment the line below in case you have `--require rails_helper` in the `.rspec` file
# that will avoid rails generators crashing because migrations haven't been run yet
# return unless Rails.env.test?
require 'rspec/rails'
require 'webmock/rspec'
WebMock.disable_net_connect!(allow_localhost: true, allow: LlmTestBackend.ollama? ? [ LlmTestBackend.host ] : [])
# Add additional requires below this line. Rails is not loaded until this point!

Rails.root.glob('spec/support/**/*.rb').sort_by(&:to_s).each { |f| require f }

# Ensures that the test database schema matches the current schema file.
# If there are pending migrations it will invoke `db:test:prepare` to
# recreate the test database by loading the schema.
# If you are not using ActiveRecord, you can remove these lines.
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end
RSpec.configure do |config|
  config.include FactoryBot::Syntax::Methods
  config.include ViewComponent::TestHelpers, type: :component

  # Live LLM regression gate (spec/evals): opt in with EVALS=1, see docs/evals.md.
  config.filter_run_excluding eval: true unless ENV["EVALS"] == "1"

  # System specs perform jobs inline; keep the auto-eval LLM run out of them.
  config.before(type: :system) do
    allow(Evaluation::PromptAutoEvalJob).to receive(:perform_later)
  end

  config.fixture_paths = [
    Rails.root.join('spec/fixtures')
  ]

  config.use_transactional_fixtures = true

  # You can uncomment this line to turn off ActiveRecord support entirely.
  # config.use_active_record = false

  # RSpec Rails uses metadata to mix in different behaviours to your tests,
  # for example enabling you to call `get` and `post` in request specs. e.g.:
  #
  #     RSpec.describe UsersController, type: :request do
  #       # ...
  #     end
  #
  # The different available types are documented in the features, such as in
  # https://rspec.info/features/8-0/rspec-rails
  #
  # You can also infer these behaviours automatically by location, e.g.
  # /spec/models would pull in the same behaviour as `type: :model` but this
  # behaviour is considered legacy and will be removed in a future version.
  #
  # To enable this behaviour uncomment the line below.
  config.infer_spec_type_from_file_location!

  # Filter lines from Rails gems in backtraces.
  config.filter_rails_from_backtrace!
  # arbitrary gems may also be filtered via:
  # config.filter_gems_from_backtrace("gem name")
end

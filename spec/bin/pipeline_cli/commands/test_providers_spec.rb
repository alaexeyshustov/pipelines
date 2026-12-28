require "rails_helper"

load Rails.root.join("bin/pipeline").to_s unless defined?(PipelineCLI)

RSpec.describe PipelineCLI::Commands::TestProviders do
  it "points an authorization failure at bin/pipeline setup --providers=<provider>" do
    allow(Emails::Adapters::GmailAdapter).to receive(:test_connection)
      .and_raise(Google::Apis::AuthorizationError.new("denied"))

    expect { described_class.new.call(providers: [ "gmail" ]) }
      .to raise_error(SystemExit).and output(/Run `bin\/pipeline setup --providers=gmail` to re-authorize\./).to_stdout
  end
end

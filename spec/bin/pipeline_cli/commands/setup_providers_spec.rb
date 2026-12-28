require "rails_helper"

load Rails.root.join("bin/pipeline").to_s unless defined?(PipelineCLI)

RSpec.describe PipelineCLI::Commands::SetupProviders do
  include GmailHelpers

  before { setup_gmail }

  after { teardown_gmail }

  def invoke(*arguments)
    Dry::CLI.new(PipelineCLI::Commands).call(arguments: [ "setup", *arguments ], out: StringIO.new, err: StringIO.new)
  end

  context "when the OAuth client secret is unset" do
    before { ENV.delete("GMAIL_API_CLIENT_SECRET") }

    it "fails naming the variable and keeps the stored gmail token" do
      expect { invoke("--providers=gmail") }
        .to raise_error(Emails::NotConfigured, /GMAIL_API_CLIENT_SECRET/)

      expect(GoogleOauthToken.where(key: "gmail")).to exist
    end
  end

  it "starts the interactive gmail flow after discarding the stored token when the client is present" do
    expect { invoke("--providers=gmail") }
      .to raise_error(Emails::GmailAuth::InteractiveAuthorizationRequired)

    expect(GoogleOauthToken.where(key: "gmail")).not_to exist
  end

  it "prints that the Drive token was saved once the drive authorization completes" do
    allow(Emails::Adapters::DriveFileFetcher).to receive(:setup).and_return(nil)

    expect { invoke("--providers=drive") }.to output(/Drive token saved\./).to_stdout
  end
end

require "rails_helper"

# lib/emails is infra and cannot reference app/repositories, so config/initializers/emails.rb injects the store.
RSpec.describe "config/initializers/emails.rb" do # rubocop:disable RSpec/DescribeClass
  it "wires the Google token store to the encrypted-table repository" do
    expect(Emails::GmailAuth.token_store).to eq(GoogleOauthTokenRepository)
  end
end

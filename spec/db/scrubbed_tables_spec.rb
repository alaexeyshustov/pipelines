require "rails_helper"

# init-worktree empties the tables in .sandbox/scrubbed_tables from a sandbox clone's copy of the dev database, because
# RAILS_MASTER_KEY reaches agents. A new encrypted table must be listed there or consciously allowed here.
RSpec.describe "sandbox scrubbed tables" do # rubocop:disable RSpec/DescribeClass
  # Encrypted, but deliberately left decryptable in clones (ADR 0004 / plan GH #268, D12): agents already receive the
  # same secrets through the gateway.
  let(:allowed_unscrubbed) { %w[email_connectors] }
  let(:scrubbed_tables_file) { Rails.root.join(".sandbox/scrubbed_tables") }
  let(:scrubbed) do
    scrubbed_tables_file.readlines(chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
  end
  let(:encrypted_tables) do
    Rails.application.eager_load!
    ActiveRecord::Base.descendants
                      .reject { |model| model.abstract_class? || !model.table_exists? }
                      .select { |model| Array(model.encrypted_attributes).any? }
                      .map(&:table_name).uniq
  end

  it "lists the Google OAuth token table" do
    expect(scrubbed).to include("google_oauth_tokens")
  end

  it "accounts for every table with encrypted attributes" do
    expect(encrypted_tables - scrubbed - allowed_unscrubbed).to be_empty
  end

  it "names only tables that exist" do
    expect(scrubbed - ActiveRecord::Base.connection.tables).to be_empty
  end
end

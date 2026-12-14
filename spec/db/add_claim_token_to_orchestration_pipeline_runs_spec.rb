require "rails_helper"

# GH #185. Assumes the planned migration db/migrate/<timestamp>_add_claim_token_to_orchestration_pipeline_runs.rb
# defining AddClaimTokenToOrchestrationPipelineRuns. The timestamp is unknown until it is written, so it is globbed.
CLAIM_TOKEN_MIGRATION_FILE =
  Dir[Rails.root.join("db/migrate/*_add_claim_token_to_orchestration_pipeline_runs.rb").to_s].first
require CLAIM_TOKEN_MIGRATION_FILE if CLAIM_TOKEN_MIGRATION_FILE

RSpec.describe "AddClaimTokenToOrchestrationPipelineRuns migration", prosopite: false do # rubocop:disable RSpec/DescribeClass
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration_class) do
    unless CLAIM_TOKEN_MIGRATION_FILE
      raise "db/migrate/*_add_claim_token_to_orchestration_pipeline_runs.rb does not exist yet"
    end

    AddClaimTokenToOrchestrationPipelineRuns
  end

  def run_migration(direction)
    ActiveRecord::Migration.suppress_messages { migration_class.new.migrate(direction) }
    Orchestration::PipelineRun.reset_column_information
  end

  def columns = connection.columns("orchestration_pipeline_runs")

  before { run_migration(:down) if columns.map(&:name).include?("claim_token") }

  it "adds a nullable string claim_token" do
    run_migration(:up)

    expect(columns.find { |c| c.name == "claim_token" }).to have_attributes(type: :string, null: true, default: nil)
  end

  it "keeps existing runs, with a nil token" do
    run = create(:orchestration_pipeline_run, status: "running")

    run_migration(:up)

    expect(connection.select_value("SELECT claim_token FROM orchestration_pipeline_runs WHERE id = #{run.id}")).to be_nil
  end

  it "removes the column on down" do
    run_migration(:up)

    run_migration(:down)

    expect(columns.map(&:name)).not_to include("claim_token")
  end
end

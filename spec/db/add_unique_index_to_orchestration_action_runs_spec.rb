require "rails_helper"

# GH #185. Assumes the planned migration db/migrate/<timestamp>_add_unique_index_to_orchestration_action_runs.rb
# defining AddUniqueIndexToOrchestrationActionRuns. The timestamp is unknown until it is written, so it is globbed.
UNIQUE_ACTION_RUNS_MIGRATION_FILE =
  Dir[Rails.root.join("db/migrate/*_add_unique_index_to_orchestration_action_runs.rb").to_s].first
require UNIQUE_ACTION_RUNS_MIGRATION_FILE if UNIQUE_ACTION_RUNS_MIGRATION_FILE

RSpec.describe "AddUniqueIndexToOrchestrationActionRuns migration", prosopite: false do # rubocop:disable RSpec/DescribeClass
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration_class) do
    unless UNIQUE_ACTION_RUNS_MIGRATION_FILE
      raise "db/migrate/*_add_unique_index_to_orchestration_action_runs.rb does not exist yet"
    end

    AddUniqueIndexToOrchestrationActionRuns
  end
  let(:pipeline_run) { create(:orchestration_pipeline_run) }
  let(:step_action) { create(:orchestration_step_action) }
  let(:other_step_action) { create(:orchestration_step_action) }

  def run_migration(direction)
    ActiveRecord::Migration.suppress_messages { migration_class.new.migrate(direction) }
    Orchestration::ActionRun.reset_column_information
  end

  def indexes = connection.indexes("orchestration_action_runs")

  def pair_index = indexes.find { |i| i.columns == %w[pipeline_run_id step_action_id] }

  def single_run_index = indexes.find { |i| i.columns == %w[pipeline_run_id] }

  def insert_action_run(status:, step_action: self.step_action, created_at: Time.current) # rubocop:disable Metrics/AbcSize
    connection.execute(<<~SQL.squish)
      INSERT INTO orchestration_action_runs (pipeline_run_id, step_action_id, status, created_at, updated_at)
      VALUES (#{pipeline_run.id}, #{step_action.id}, #{connection.quote(status)},
              #{connection.quote(created_at.utc.to_fs(:db))}, #{connection.quote(created_at.utc.to_fs(:db))})
    SQL
    connection.select_value("SELECT last_insert_rowid()")
  end

  def surviving_ids(step_action = self.step_action)
    connection.select_values(
      "SELECT id FROM orchestration_action_runs WHERE pipeline_run_id = #{pipeline_run.id} " \
      "AND step_action_id = #{step_action.id} ORDER BY id"
    )
  end

  # Back to the pre-migration shape, so duplicates can be inserted.
  before { run_migration(:down) if pair_index&.unique }

  describe "up" do
    it "adds a unique index on (pipeline_run_id, step_action_id)" do
      run_migration(:up)

      expect(pair_index).to have_attributes(unique: true)
    end

    it "drops the redundant single-column pipeline_run_id index" do
      run_migration(:up)

      expect(single_run_index).to be_nil
    end

    it "keeps the completed row when a newer duplicate failed" do
      completed = insert_action_run(status: "completed", created_at: 2.hours.ago)
      insert_action_run(status: "failed", created_at: 1.hour.ago)

      run_migration(:up)

      expect(surviving_ids).to eq([ completed ])
    end

    it "keeps the newest completed row among several completed duplicates" do
      insert_action_run(status: "completed", created_at: 3.hours.ago)
      newest_completed = insert_action_run(status: "completed", created_at: 2.hours.ago)
      insert_action_run(status: "running", created_at: 1.hour.ago)

      run_migration(:up)

      expect(surviving_ids).to eq([ newest_completed ])
    end

    it "keeps the newest row when none of the duplicates completed" do
      insert_action_run(status: "failed", created_at: 2.hours.ago)
      newest = insert_action_run(status: "running", created_at: 1.hour.ago)

      run_migration(:up)

      expect(surviving_ids).to eq([ newest ])
    end

    it "leaves rows of other step actions and non-duplicates alone" do
      only = insert_action_run(status: "failed")
      other = insert_action_run(status: "completed", step_action: other_step_action)

      run_migration(:up)

      expect(surviving_ids).to eq([ only ])
      expect(surviving_ids(other_step_action)).to eq([ other ])
    end

    it "collapses every group of duplicates independently", :aggregate_failures do
      insert_action_run(status: "failed", created_at: 3.hours.ago)
      newest_failed = insert_action_run(status: "failed", created_at: 2.hours.ago)
      completed = insert_action_run(status: "completed", step_action: other_step_action, created_at: 3.hours.ago)
      insert_action_run(status: "pending", step_action: other_step_action, created_at: 1.hour.ago)

      run_migration(:up)

      expect(surviving_ids).to eq([ newest_failed ])
      expect(surviving_ids(other_step_action)).to eq([ completed ])
    end

    it "breaks a created_at tie by the highest id" do
      stamp = 1.hour.ago
      insert_action_run(status: "failed", created_at: stamp)
      newest = insert_action_run(status: "failed", created_at: stamp)

      run_migration(:up)

      expect(surviving_ids).to eq([ newest ])
    end

    it "keeps the same step action's rows of different pipeline runs" do
      other_run = create(:orchestration_pipeline_run)
      mine = insert_action_run(status: "failed")
      connection.execute(<<~SQL.squish)
        INSERT INTO orchestration_action_runs (pipeline_run_id, step_action_id, status, created_at, updated_at)
        VALUES (#{other_run.id}, #{step_action.id}, 'failed', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      SQL

      run_migration(:up)

      expect(connection.select_value("SELECT COUNT(*) FROM orchestration_action_runs WHERE step_action_id = #{step_action.id}")).to eq(2)
      expect(surviving_ids).to eq([ mine ])
    end

    it "rejects a duplicate afterwards" do
      run_migration(:up)
      insert_action_run(status: "pending")

      expect { insert_action_run(status: "pending") }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "succeeds on an empty table" do
      expect { run_migration(:up) }.not_to raise_error
    end
  end

  describe "down" do
    it "restores the single-column pipeline_run_id index and drops the unique pair index" do
      run_migration(:up)

      run_migration(:down)

      expect(single_run_index).to be_present
      expect(pair_index&.unique).to be_falsey
    end
  end
end

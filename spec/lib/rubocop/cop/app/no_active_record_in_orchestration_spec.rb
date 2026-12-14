require "support/rubocop_support"
require "rubocop/cop/app_cops"

RSpec.describe RuboCop::Cop::App::NoActiveRecordInOrchestration, :config do
  let(:file) { "lib/orchestration/pipeline_runner.rb" }
  let(:message) { "Orchestration reads and writes records through a repository (app/repositories), not ActiveRecord." }

  it "registers an offense for a write on a record" do
    expect_offense(<<~RUBY, file)
      @pipeline_run.update!(status: "running")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
      action_run.update_columns(heartbeat_at: Time.current)
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
      record.save
      ^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for a query on an association or relation, once per chain" do
    expect_offense(<<~RUBY, file)
      @step.step_actions.pluck(:output_key)
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
      @pipeline.enabled_steps.includes(:step_actions).where(enabled: true).to_a
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
      @pipeline_run.action_runs.create!(status: "pending")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for safe-navigation calls, once per chain" do
    expect_offense(<<~RUBY, file)
      action_run&.update!(status: "failed")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
      step&.step_actions&.pluck(:output_key)
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
      run.action_runs&.where(status: "pending")&.update_all(status: "failed")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for group" do
    expect_offense(<<~RUBY, file)
      relation.group(:status).count
      ^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for a query chained on a scope of a model constant" do
    expect_offense(<<~RUBY, file)
      Email.tagged.where(id: ids).ids
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "leaves calls on a constant to ArchSpec and calls without a receiver to the class itself" do
    expect_no_offenses(<<~RUBY, file)
      Orchestration::ActionRun.where(id: ids)
      ApplicationRepository.transaction { save!(pipeline, label) }
    RUBY
  end

  it "registers no offense for repository calls or hash and array methods" do
    expect_no_offenses(<<~RUBY, file)
      Orchestration::PipelineRunRepository.start(@pipeline_run)
      previous_outputs.update("key" => 1)
      gone.delete(checksum)
      ids.uniq.filter_map { |id| records[id] }
    RUBY
  end

  it "registers no offense outside lib/orchestration" do
    expect_no_offenses(<<~RUBY, "app/repositories/orchestration/pipeline_run_repository.rb")
      run.update!(status: "running")
    RUBY
  end

  it "registers no offense in the specs of lib/orchestration" do
    expect_no_offenses(<<~RUBY, "/repo/spec/lib/orchestration/pipeline_runner_spec.rb")
      run.update!(status: "running")
    RUBY
  end

  it "registers an offense for an absolute path under lib/orchestration" do
    expect_offense(<<~RUBY, "/repo/lib/orchestration/pipeline_runner.rb")
      run.update!(status: "running")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end
end

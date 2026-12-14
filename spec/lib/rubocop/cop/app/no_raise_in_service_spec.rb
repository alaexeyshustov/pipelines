require "support/rubocop_support"
require "rubocop/cop/app_cops"

RSpec.describe RuboCop::Cop::App::NoRaiseInService, :config do
  let(:file) { "app/services/foo_service.rb" }
  let(:message) { "Services return failures in their Result instead of raising (ServiceResult)." }

  it "registers an offense for raise with an error class" do
    expect_offense(<<~RUBY, file)
      raise Unsupported, "Cannot read it"
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for a bare re-raise and for fail" do
    expect_offense(<<~RUBY, file)
      begin
        work
      rescue StandardError
        raise
        ^^^^^ #{message}
      end
      fail "boom"
      ^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for raise on a model or another receiver-less helper" do
    expect_offense(<<~RUBY, file)
      @status or raise "must read the status first"
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers an offense for raise on Kernel or self" do
    expect_offense(<<~RUBY, file)
      Kernel.raise Invalid
      ^^^^^^^^^^^^^^^^^^^^ #{message}
      ::Kernel.raise Invalid
      ^^^^^^^^^^^^^^^^^^^^^^ #{message}
      self.raise Invalid
      ^^^^^^^^^^^^^^^^^^ #{message}
    RUBY
  end

  it "registers no offense for ActiveRecord::Rollback" do
    expect_no_offenses(<<~RUBY, file)
      raise ActiveRecord::Rollback
      raise(::ActiveRecord::Rollback) if errors.any?
      raise ActiveRecord::Rollback.new
      Kernel.raise ActiveRecord::Rollback
    RUBY
  end

  it "registers no offense for a raise inside a transaction block with numbered or it parameters" do
    expect_no_offenses(<<~RUBY, file)
      Interview.transaction { raise Invalid if _1 }
      Interview.transaction { raise Invalid if it }
    RUBY
  end

  it "registers no offense for a raise inside a transaction block, which rolls it back" do
    expect_no_offenses(<<~RUBY, file)
      Interview.transaction do
        record.save!
        raise Conflict, "taken" if taken?
      end
      ActiveRecord::Base.transaction { raise Invalid unless valid? }
    RUBY
  end

  it "registers an offense for a raise in a block that is not a transaction" do
    expect_offense(<<~RUBY, file)
      items.each do |item|
        raise Invalid unless item.valid?
        ^^^^^^^^^^^^^ #{message}
      end
    RUBY
  end

  it "registers no offense for a method call on a receiver named raise" do
    expect_no_offenses(<<~RUBY, file)
      notifier.raise("alert")
    RUBY
  end

  it "registers no offense outside app/services" do
    expect_no_offenses(<<~RUBY, "app/jobs/foo_job.rb")
      raise result.error
    RUBY
  end
end

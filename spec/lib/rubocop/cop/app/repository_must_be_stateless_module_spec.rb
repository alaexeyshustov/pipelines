require "support/rubocop_support"
require "rubocop/cop/app_cops"

RSpec.describe RuboCop::Cop::App::RepositoryMustBeStatelessModule, :config do
  let(:file) { "app/repositories/email_repository.rb" }

  it "registers an offense for a class in app/repositories" do
    expect_offense(<<~RUBY, file)
      class EmailRepository
      ^^^^^^^^^^^^^^^^^^^^^ Repositories must be stateless modules, not classes.
      end
    RUBY
  end

  it "registers an offense for an instance method in a repository" do
    expect_offense(<<~RUBY, file)
      module EmailRepository
        def find_all
        ^^^^^^^^^^^^ Repositories must define `def self.` methods, not instance methods.
        end
      end
    RUBY
  end

  it "registers no offense for a module with def self. methods and Data.define constants" do
    expect_no_offenses(<<~RUBY, file)
      module EmailRepository
        Row = Data.define(:id)
        def self.find_all
          []
        end
      end
    RUBY
  end

  it "registers no offense outside app/repositories" do
    expect_no_offenses(<<~RUBY, "app/models/email.rb")
      class Email
        def pending?
          true
        end
      end
    RUBY
  end
end

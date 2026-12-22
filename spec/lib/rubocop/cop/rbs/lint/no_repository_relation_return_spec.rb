require "support/rubocop_support"
require "rubocop/cop/rbs/lint/no_repository_relation_return"

RSpec.describe RuboCop::Cop::RBS::Lint::NoRepositoryRelationReturn, :config do
  let(:file) { "sig/app/repositories/email_repository.rbs" }

  it "registers an offense when a public repository method returns ActiveRecord::Relation" do
    source = <<~RBS
      module EmailRepository
        def self.pending: () -> ActiveRecord::Relation
      end
    RBS

    expect(inspect_rbs_source(source, file:).map(&:message)).to contain_exactly(described_class::MSG)
  end

  it "registers an offense for model-specific ActiveRecord_Relation" do
    source = <<~RBS
      module EmailRepository
        def self.pending: () -> Email::ActiveRecord_Relation
      end
    RBS

    expect(inspect_rbs_source(source, file:).map(&:message)).to contain_exactly(described_class::MSG)
  end

  it "registers no offense for private repository helper returning ActiveRecord::Relation" do
    source = <<~RBS
      module EmailRepository
        private def self.base: () -> ActiveRecord::Relation
      end
    RBS

    expect(inspect_rbs_source(source, file:)).to be_empty
  end

  it "registers no offense when returning records, arrays, or ids" do
    source = <<~RBS
      module EmailRepository
        def self.pending: () -> Array[Email]
        def self.ids: () -> Array[Integer]
      end
    RBS

    expect(inspect_rbs_source(source, file:)).to be_empty
  end

  it "registers no offense outside sig/app/repositories/" do
    source = <<~RBS
      class Email
        def self.pending: () -> ActiveRecord::Relation
      end
    RBS

    expect(inspect_rbs_source(source, file: "sig/app/models/email.rbs")).to be_empty
  end
end

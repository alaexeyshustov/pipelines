require "support/rubocop_support"
require "rubocop/cop/rbs/style/no_nil_return"

RSpec.describe RuboCop::Cop::RBS::Style::NoNilReturn, :config do
  def offense_messages(source)
    inspect_rbs_source(source).map(&:message)
  end

  it "registers an offense for a method returning bare nil" do
    source = <<~RBS
      class Foo
        def reset: () -> nil
      end
    RBS

    expect(offense_messages(source)).to contain_exactly(described_class::MSG)
  end

  it "registers no offense for void return type" do
    source = <<~RBS
      class Foo
        def reset: () -> void
      end
    RBS

    expect(inspect_rbs_source(source)).to be_empty
  end

  it "registers no offense for nullable return types" do
    source = <<~RBS
      class Foo
        def find: () -> String?
        def lookup: () -> (Integer | nil)
      end
    RBS

    expect(inspect_rbs_source(source)).to be_empty
  end

  it "ignores initialize (handled by RBS/Style/InitializeReturnType)" do
    source = <<~RBS
      class Foo
        def initialize: () -> nil
      end
    RBS

    expect(inspect_rbs_source(source)).to be_empty
  end
end

require "support/rubocop_support"
require "rubocop/cop/app_cops"

RSpec.describe RuboCop::Cop::App::FormObjectMustBeNamespaced, :config do
  it "registers an offense for a top-level form class outside BaseForm" do
    expect_offense(<<~RUBY, "app/forms/foo_form.rb")
      class FooForm < ::BaseForm
      ^^^^^^^^^^^^^ Place form objects in a namespace directory under `app/forms/<namespace>/`.
      end
    RUBY
  end

  it "registers no offense for app/forms/base_form.rb" do
    expect_no_offenses(<<~RUBY, "app/forms/base_form.rb")
      class BaseForm
      end
    RUBY
  end

  it "registers no offense for a namespaced form under app/forms/<namespace>/" do
    expect_no_offenses(<<~RUBY, "app/forms/orchestration/pipeline_run_form.rb")
      module Orchestration
        class PipelineRunForm < ::BaseForm
        end
      end
    RUBY
  end
end

module Orchestration
  # The body of the "Run this step" dialog: the step to run and the initial input fields of the pipeline.
  class StepRunInputComponent < ViewComponent::Base
    def initialize(form:, schema:, step_id:, name_prefix: nil)
      @form        = form
      @schema      = schema
      @step_id     = step_id
      @name_prefix = name_prefix
    end

    def call
      safe_join([
        hidden_field_tag(:step_id, @step_id, id: nil),
        render(UI::JsonFieldsComponent.new(form: @form, schema: @schema, name_prefix: @name_prefix))
      ])
    end
  end
end

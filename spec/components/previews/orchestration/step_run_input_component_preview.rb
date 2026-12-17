module Orchestration
  class StepRunInputComponentPreview < ViewComponent::Preview
    SCHEMA = { "properties" => { "date" => { "type" => "string", "format" => "date" } }, "required" => %w[date] }.freeze

    def default
      render(Orchestration::StepRunInputComponent.new(form: nil, schema: SCHEMA, step_id: 1, name_prefix: "initial_input"))
    end
  end
end

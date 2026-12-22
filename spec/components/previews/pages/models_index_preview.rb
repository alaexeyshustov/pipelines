module Pages
  class ModelsIndexPreview < ViewComponent::Preview
    layout "application"

    def default
      render_with_template(template: "pages/models_index_preview/default")
    end
  end
end

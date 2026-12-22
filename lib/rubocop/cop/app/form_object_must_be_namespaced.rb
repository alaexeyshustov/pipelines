module RuboCop
  module Cop
    module App
      class FormObjectMustBeNamespaced < Base
        MSG = "Place form objects in a namespace directory under `app/forms/<namespace>/`.".freeze
        TOP_LEVEL_FORM = %r{(?:\A|/)app/forms/[^/]+\.rb\z}

        def on_class(node)
          return unless top_level_form?
          return if node.each_ancestor(:class).any?
          return if node.identifier.short_name == :BaseForm

          add_offense(node.loc.keyword.join(node.identifier.source_range), message: MSG)
        end

        private

        def top_level_form?
          path = processed_source.path
          path.match?(TOP_LEVEL_FORM) && !path.end_with?("/base_form.rb") && path != "app/forms/base_form.rb"
        end
      end
    end
  end
end

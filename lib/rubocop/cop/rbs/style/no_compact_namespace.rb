module RuboCop
  module Cop
    module RBS
      module Style
        class NoCompactNamespace < RuboCop::RBS::CopBase
          MSG = "Open full namespace blocks instead of a compact `%<name>s`.".freeze

          def on_rbs_class(decl)
            return if decl.name.namespace.path.empty?

            name_location = decl.location&.[](:name)
            add_offense(location_to_range(name_location), message: format(MSG, name: decl.name))
          end
          alias on_rbs_module on_rbs_class
        end
      end
    end
  end
end

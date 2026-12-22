module RuboCop
  module Cop
    module RBS
      module Style
        class NoNilReturn < RuboCop::RBS::CopBase
          MSG = "Use `void` instead of `nil` for side-effect-only methods (or a nullable type if `nil` is meaningful).".freeze

          def on_rbs_def(decl)
            return if decl.name == :initialize

            decl.overloads.each do |overload|
              return_type = overload.method_type.type.return_type
              next unless return_type.is_a?(::RBS::Types::Bases::Nil)

              add_offense(location_to_range(return_type.location), message: MSG)
            end
          end
        end
      end
    end
  end
end

module RuboCop
  module Cop
    module RBS
      module Lint
        class NoRepositoryRelationReturn < RuboCop::RBS::CopBase
          MSG = "Repository methods must return records, arrays of records, or ids, not `ActiveRecord::Relation`.".freeze

          def on_rbs_def(decl)
            return unless repository_sig?
            return if decl.visibility == :private

            decl.overloads.each do |overload|
              check_return_type(overload.method_type.type.return_type)
            end
          end

          private

          def repository_sig?
            processed_source.path.include?("sig/app/repositories/")
          end

          def check_return_type(type)
            on_type([ ::RBS::Types::ClassInstance ], type) do |instance|
              next unless instance.is_a?(::RBS::Types::ClassInstance) && relation_type?(instance)

              add_offense(location_to_range(instance.location), message: MSG)
            end
          end

          def relation_type?(instance)
            name = instance.name.to_s
            name.end_with?("ActiveRecord::Relation", "ActiveRecord_Relation")
          end
        end
      end
    end
  end
end

module RuboCop
  module Cop
    module App
      class RepositoryMustBeStatelessModule < Base
        CLASS_MSG = "Repositories must be stateless modules, not classes.".freeze
        INSTANCE_DEF_MSG = "Repositories must define `def self.` methods, not instance methods.".freeze

        def on_class(node)
          return unless repository_file?

          add_offense(node.loc.keyword.join(node.identifier.source_range), message: CLASS_MSG)
        end

        def on_def(node)
          return unless repository_file?

          add_offense(node.loc.keyword.join(node.loc.name), message: INSTANCE_DEF_MSG)
        end

        private

        def repository_file?
          processed_source.path.include?("app/repositories/")
        end
      end
    end
  end
end

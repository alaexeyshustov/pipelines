module RuboCop
  module Cop
    module App
      # Services never raise (GH #230): they rescue what they expect at their +call+ boundary and return the error in
      # their Result (see ServiceResult). The one exception rolls a transaction back: +raise ActiveRecord::Rollback+, or
      # any raise inside a +transaction+ block.
      class NoRaiseInService < Base
        MSG = "Services return failures in their Result instead of raising (ServiceResult).".freeze
        RESTRICT_ON_SEND = %i[raise fail].freeze

        def on_send(node)
          return unless service_file?
          return unless node.receiver.nil?
          return if rollback?(node) || inside_transaction?(node)

          add_offense(node)
        end

        private

        def service_file?
          processed_source.path.include?("app/services/")
        end

        def rollback?(node)
          error = node.first_argument
          error&.const_type? && error.const_name.to_s.delete_prefix("::") == "ActiveRecord::Rollback"
        end

        def inside_transaction?(node)
          node.each_ancestor(:block).any? { |block| block.method?(:transaction) }
        end
      end
    end
  end
end

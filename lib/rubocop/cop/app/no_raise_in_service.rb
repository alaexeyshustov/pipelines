module RuboCop
  module Cop
    module App
      # Exempts ActiveRecord::Rollback and raises inside transaction blocks, which roll back transactions.
      class NoRaiseInService < Base
        MSG = "Services return failures in their Result instead of raising (ServiceResult).".freeze
        RESTRICT_ON_SEND = %i[raise fail].freeze

        def on_send(node)
          return unless service_file?
          return unless kernel_raise?(node.receiver)
          return if rollback?(node) || inside_transaction?(node)

          add_offense(node)
        end

        private

        def service_file?
          processed_source.path.include?("app/services/")
        end

        # raise, Kernel.raise or self.raise; `notifier.raise` is some other method.
        def kernel_raise?(receiver)
          return true unless receiver

          receiver.self_type? || (receiver.const_type? && receiver.const_name.to_s.delete_prefix("::") == "Kernel")
        end

        def rollback?(node)
          error = node.first_argument
          error = error.receiver if error&.send_type? && error.method?(:new)
          error&.const_type? && error.const_name.to_s.delete_prefix("::") == "ActiveRecord::Rollback"
        end

        def inside_transaction?(node)
          node.each_ancestor(:any_block).any? { |block| block.method?(:transaction) }
        end
      end
    end
  end
end

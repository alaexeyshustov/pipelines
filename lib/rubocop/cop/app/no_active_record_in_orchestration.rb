module RuboCop
  module Cop
    module App
      # Orchestration (lib/orchestration) reads and writes records through app/repositories, the persistence layer
      # (GH #230). ArchSpec's +cannot_call+ rule in Archspec.rb covers calls on a model constant (`Email.where`), since
      # it resolves constants only; this cop covers the receivers ArchSpec cannot type: records, relations and
      # associations (`run.update!`, `step.step_actions.pluck`, `Email.tagged.where`). A call without a receiver is the
      # class's own method and is left alone.
      class NoActiveRecordInOrchestration < Base
        MSG = "Orchestration reads and writes records through a repository (app/repositories), not ActiveRecord.".freeze
        METHODS = %i[
          where find_by find_by! pluck pick ids exists? includes preload eager_load joins left_joins order reorder group
          find_each find_in_batches in_batches maximum minimum
          create create! update! update_column update_columns update_all save save! destroy destroy! destroy_all
          delete_all insert_all upsert_all touch increment! decrement! toggle! reload lock! with_lock transaction
          find_or_create_by find_or_create_by! find_or_initialize_by
        ].freeze
        RESTRICT_ON_SEND = METHODS

        def on_send(node)
          return unless orchestration_file?

          receiver = node.receiver
          return unless receiver
          return if receiver.const_type?
          return if chained_into_flagged_call?(node)

          add_offense(node)
        end
        alias on_csend on_send

        private

        def orchestration_file?
          path = processed_source.path
          path.match?(%r{(?:\A|/)lib/orchestration/}) && !path.match?(%r{(?:\A|/)spec/})
        end

        # The outermost flagged call of a chain reports the whole expression once.
        def chained_into_flagged_call?(node)
          node.each_ancestor(:call).any? { |ancestor| METHODS.include?(ancestor.method_name) && chain_contains?(ancestor, node) }
        end

        def chain_contains?(outer, node)
          current = outer.receiver
          current = current.receiver while current&.call_type? && !current.equal?(node)
          current.equal?(node)
        end
      end
    end
  end
end

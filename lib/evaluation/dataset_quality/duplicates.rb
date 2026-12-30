module Evaluation
  module DatasetQuality
    # Finds samples with the same content. A sample seeded from a run (source_run_id) is keyed by input only, since
    # its tool calls come from the run, not from the author.
    module Duplicates
      def self.call(samples:, others:)
        keyed = samples.map { |sample| keys_for(sample) }
        { exact: exact(keyed), conflicting: conflicting(keyed), cross_dataset: cross_dataset(keyed, others) }
      end

      def self.keys_for(sample)
        input_key = ContentKey.call(input: sample[:input], expected_tool_calls: nil)
        full_key = ContentKey.call(input: sample[:input], expected_tool_calls: sample[:expected_tool_calls])
        seeded = !sample[:source_run_id].nil?
        { id: sample[:id], input_key:, full_key:, seeded:, key: seeded ? input_key : full_key }
      end

      def self.exact(keyed)
        id_groups(keyed.group_by { |item| item[:key] }.values)
      end

      def self.conflicting(keyed)
        groups = keyed.reject { |item| item[:seeded] }.group_by { |item| item[:input_key] }.values
        id_groups(groups.select { |group| group.map { |item| item[:full_key] }.uniq.size > 1 })
      end

      def self.cross_dataset(keyed, others)
        return if others.nil?

        by_key = others.group_by { |other| ContentKey.call(input: other[:input], expected_tool_calls: nil) }
        keyed.sort_by { |item| item[:id] }.filter_map do |item|
          matches = by_key.fetch(item[:input_key], [])
          { sample_id: item[:id], other: matches.map { |match| match.slice(:dataset_id, :sample_id) } } if matches.any?
        end
      end

      def self.id_groups(groups)
        found = groups.select { |group| group.size > 1 }
                      .map { |group| { sample_ids: group.map { |item| item[:id] }.sort } } # : Array[duplicate_group]
        found.sort_by { |group| group[:sample_ids] }
      end

      private_class_method :keys_for, :exact, :conflicting, :cross_dataset, :id_groups
    end
  end
end

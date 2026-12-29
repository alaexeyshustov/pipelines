module Evaluation
  module DatasetQuality
    # Labels samples by how the variants (prompt, model) graded them. A sample every variant passes or fails
    # separates nothing; a mixed one tells variants apart.
    module Discrimination
      LABELS = { "pass" => :always_pass, "fail" => :always_fail }.freeze

      def self.call(rows:, sample_ids:)
        variants = rows.map { |row| [ row[:prompt_id], row[:sample_model] ] }.uniq.size
        verdicts = variant_verdicts(rows, sample_ids)
        {
          status: variants < 2 ? "insufficient" : "ok",
          experiments: rows.pluck(:experiment_id).uniq.size,
          variants:,
          labels: labels(verdicts, sample_ids),
          inconsistent: verdicts.select { |_, votes| votes.value?(:tie) }.keys.sort
        }
      end

      # { sample_id => { variant => "pass" | "fail" | :tie } }, ungraded variants left out.
      def self.variant_verdicts(rows, sample_ids)
        wanted_ids = sample_ids.to_set
        wanted = rows.select { |row| wanted_ids.include?(row[:dataset_sample_id]) }
        wanted.group_by { |row| row[:dataset_sample_id] }.transform_values do |sample_rows|
          sample_rows.group_by { |row| [ row[:prompt_id], row[:sample_model] ] }
                     .transform_values { |variant_rows| majority(variant_rows) }.compact
        end
      end

      def self.majority(variant_rows)
        votes = variant_rows.group_by { |row| row[:experiment_id] }.values.filter_map { |group| experiment_verdict(group) }
        pass = votes.count("pass")
        fail_count = votes.count("fail")
        return if votes.empty?

        return :tie if pass == fail_count

        pass > fail_count ? "pass" : "fail"
      end

      def self.experiment_verdict(group)
        passed = group.pluck(:passed).reject(&:nil?)
        return if passed.empty?

        passed.all? ? "pass" : "fail"
      end

      def self.labels(verdicts, sample_ids)
        labels = { always_pass: [], always_fail: [], mixed: [], ungraded: [] } # : discrimination_labels
        sample_ids.sort.each do |id|
          votes = (verdicts[id] || {}).values.reject { |vote| vote == :tie }
          labels[label_for(votes)] << id
        end
        labels
      end

      def self.label_for(votes)
        return :ungraded if votes.size < 2

        votes.uniq.one? ? LABELS.fetch(votes.first) : :mixed
      end

      private_class_method :variant_verdicts, :majority, :experiment_verdict, :labels, :label_for
    end
  end
end

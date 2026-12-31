module Evaluation
  module DatasetQuality
    # Do the variants rank the same on this dataset as on production samples? The share of variant pairs both
    # row sets order alike. Pairs tied in either set are counted apart. Uncalibrated.
    module Agreement
      MIN_SHARED_VARIANTS = 3

      def self.call(rows:, production_rows:)
        ours = pass_rates(rows)
        theirs = pass_rates(production_rows)
        shared = ours.keys & theirs.keys
        return summary("insufficient", shared.size, 0, 0) if shared.size < MIN_SHARED_VARIANTS

        compare(shared, ours, theirs)
      end

      def self.compare(shared, ours, theirs)
        ties, pairs = orders(shared, ours, theirs).partition { |order| order.include?(0) }
        summary("ok", shared.size, pairs.size, pairs.count { |order| order.uniq.one? }, ties.size)
      end

      # One [ours, theirs] comparison (-1, 0, 1) per pair of shared variants.
      def self.orders(shared, ours, theirs)
        shared.combination(2).map { |a, b| [ ours[a] <=> ours[b], theirs[a] <=> theirs[b] ] }
      end

      def self.summary(status, shared, pairs, agreeing, ties = 0)
        agreement = pairs.zero? ? nil : Rational(agreeing, pairs).round(2).to_f
        { status:, shared_variants: shared, pairs:, agreeing_pairs: agreeing, ties:, agreement: }
      end

      # { variant => pass rate }, pooled over the variant's per-experiment, per-sample verdicts; ungraded variants left out.
      def self.pass_rates(rows)
        rows.group_by { |row| [ row[:prompt_id], row[:sample_model] ] }.filter_map do |variant, variant_rows|
          verdicts = variant_rows.group_by { |row| [ row[:experiment_id], row[:dataset_sample_id] ] }.values.filter_map { |group| Verdict.call(group) }
          [ variant, Rational(verdicts.count("pass"), verdicts.size) ] unless verdicts.empty?
        end.to_h
      end

      private_class_method :compare, :orders, :summary, :pass_rates
    end
  end
end

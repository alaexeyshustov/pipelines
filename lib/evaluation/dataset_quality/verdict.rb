module Evaluation
  module DatasetQuality
    # One experiment's verdict on one sample: "fail" when any metric result failed, "pass" when at least one
    # was graded and all graded ones passed, nil when none was graded.
    module Verdict
      def self.call(rows)
        passed = rows.pluck(:passed).reject(&:nil?)
        return if passed.empty?

        passed.all? ? "pass" : "fail"
      end
    end
  end
end

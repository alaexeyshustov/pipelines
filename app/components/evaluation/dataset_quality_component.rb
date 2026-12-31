module Evaluation
  # Renders the stored quality report (string-keyed JSON) from loaded data only; never raw sample input.
  class DatasetQualityComponent < ViewComponent::Base
    DISCRIMINATION_LABELS = {
      "always_pass" => "Always pass", "always_fail" => "Always fail", "mixed" => "Mixed", "ungraded" => "Ungraded"
    }.freeze

    def initialize(dataset:, state:, experiments_since:)
      @dataset = dataset
      @state = state
      @experiments_since = experiments_since
    end

    private

    def report = @dataset.quality_report || {}

    def computed? = @state != :not_computed

    def stale? = @state == :stale

    def computed_at = @dataset.quality_computed_at&.strftime("%Y-%m-%d %H:%M")

    def experiments_since_label
      pluralize(@experiments_since, "experiment") + " since computed" if @experiments_since.positive?
    end

    def validity = section("validity")

    def duplicates = section("duplicates")

    def discrimination = section("discrimination")

    def near_duplicates = section("near_duplicates")

    def diversity = section("diversity")

    def realism = section("realism")

    def coverage = section("coverage")

    def agreement = section("agreement")

    def agreement_label
      data = agreement
      case data["status"]
      when "ok" then agreement_ok_label(data)
      when "insufficient" then "Not enough data: #{pluralize(data['shared_variants'].to_i, 'shared variant')} (3 needed)"
      when "no_production" then "No production datasets to compare with"
      when "not_applicable" then "Not applicable to a production dataset"
      else "Not computed"
      end
    end

    def agreement_ok_label(data)
      ties = data["ties"].to_i
      text = "#{number_label(data['agreement'])}: #{data['agreeing_pairs'].to_i} of #{data['pairs'].to_i} variant pairs ranked alike"
      ties.positive? ? "#{text}, #{pluralize(ties, 'tie')} left out" : text
    end

    def coverage_hints = records(coverage["hints"]).grep(Hash).select { |entry| entry["hint"].is_a?(String) }

    def uncovered_hints = Array(coverage["uncovered"]).grep(String)

    def coverage_status_label
      case coverage["status"]
      when "no_hints" then "This dataset has no hints"
      when "too_large" then "Too large to check"
      when "unavailable" then "Unavailable (#{coverage['error']})"
      else coverage["status"].to_s
      end
    end

    # Older reports have no semantic sections, and reports from the rake task store them as null.
    def semantic_missing?(section) = section.empty?

    def semantic_state_label(section)
      case section["status"]
      when "unavailable" then "Unavailable (#{section['error']})"
      when "too_large" then "Too large to check (#{section['samples']} samples)"
      when "no_production" then "No production samples to compare with"
      when "not_applicable" then "Not applicable to a production dataset"
      when "insufficient" then "Not enough samples"
      else section["status"].to_s
      end
    end

    def near_duplicate_labels
      records(near_duplicates["pairs"]).map { |pair| "#{ids_label(pair['sample_ids'])} (#{number_label(pair['similarity'])})" }
    end

    def number_label(value) = value.is_a?(Numeric) ? format("%.2f", value) : "n/a"

    def section(key)
      value = report[key]
      value.is_a?(Hash) ? value : {}
    end

    def records(value)
      Array(value) # : Array[Hash[String, json_object_value]]
    end

    def invalid_samples = records(validity["invalid"])

    def exact_groups = records(duplicates["exact"]).map { |group| ids_label(group["sample_ids"]) }

    def conflicting_groups = records(duplicates["conflicting"]).map { |group| ids_label(group["sample_ids"]) }

    def cross_dataset = duplicates["cross_dataset"]

    def cross_dataset_labels
      records(cross_dataset).map do |entry|
        others = records(entry["other"]).map { |o| "dataset #{o['dataset_id']} sample #{o['sample_id']}" }.join(", ")
        "sample #{entry['sample_id']} matches #{others}"
      end
    end

    def label_ids(key)
      labels = discrimination["labels"]
      ids_label(labels.is_a?(Hash) ? labels[key] : nil)
    end

    def ids_label(ids)
      list = Array(ids) # : Array[json_object_value]
      list.empty? ? "none" : list.map { |id| "##{id}" }.join(", ")
    end
  end
end

module Evaluation
  # Renders from loaded rows only (no queries).
  class DatasetListComponent < ViewComponent::Base
    def initialize(rows:)
      @rows = rows
    end

    private

    def name_cell(row)
      link_to(row.dataset.name, evaluation_dataset_path(row.dataset), class: "text-blue-600 hover:underline")
    end

    def quality_cell(row)
      return "Not computed" if row.quality_state == :not_computed

      computed = row.dataset.quality_computed_at&.strftime("%Y-%m-%d %H:%M")
      row.quality_state == :stale ? "Stale (computed #{computed})" : "Computed #{computed}"
    end
  end
end

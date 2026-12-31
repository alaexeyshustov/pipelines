module Evaluation
  class DatasetListComponentPreview < ViewComponent::Preview
    def default
      render(Evaluation::DatasetListComponent.new(rows: [
        row("Production sample", "db", :not_computed, 20),
        row("Gate", "file", :fresh, 12, computed: true),
        row("Synthetic", "db", :stale, 8, computed: true)
      ]))
    end

    def empty
      render(Evaluation::DatasetListComponent.new(rows: []))
    end

    private

    def row(name, source, state, count, computed: false)
      dataset = Evaluation::Dataset.new(
        id: name.hash.abs % 1000, name: name, agent_name: "Emails::ClassifyAgent", source: source,
        quality_report: computed ? { "version" => 1 } : nil, quality_computed_at: computed ? 2.hours.ago : nil
      )
      Evaluation::DatasetIndexQuery::Row.new(dataset: dataset, sample_count: count, quality_state: state)
    end
  end
end

module TagPages
  class FilterForm < ::BaseForm
    DEFAULT_DAYS = 90
    TYPES = %w[email document].freeze

    attribute :q, :string
    attribute :subtag, :string
    attribute :type, :string
    attribute :from, :date
    attribute :to, :date

    def query
      q.to_s.strip.presence
    end

    def subtag_name
      subtag.presence
    end

    # Anchor on +to+ when present so an old +to+ date never produces an inverted range.
    def from_date
      from || ((to || Time.zone.today) - DEFAULT_DAYS)
    end

    def to_date
      to
    end

    def include_emails?
      type != "document"
    end

    def include_documents?
      type != "email"
    end

    def to_params
      { q: query, subtag: subtag_name, type: TYPES.include?(type) ? type : nil, from: from, to: to }.compact_blank
    end
  end
end

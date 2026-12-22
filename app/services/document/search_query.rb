class Document::SearchQuery
  Hit = Data.define(:document, :rank, :snippet)
  Result = Data.define(:hits)

  def self.call(query, limit: 20, mode: :text)
    new(query, limit:, mode:).call
  end

  def initialize(query, limit:, mode:)
    @query = query
    @limit = limit
    @mode = mode
  end

  def call
    hits = Document.ranked_search(@query, mode: @mode, limit: @limit).map { |hit| Hit.new(document: hit.record, rank: hit.rank, snippet: hit.snippet) } # steep:ignore
    Result.new(hits:)
  end
end

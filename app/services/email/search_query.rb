class Email::SearchQuery
  Hit = Data.define(:email, :rank, :snippet)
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
    hits = Email.ranked_search(@query, mode: @mode, limit: @limit).map { |hit| Hit.new(email: hit.record, rank: hit.rank, snippet: hit.snippet) } # steep:ignore
    Result.new(hits:)
  end
end

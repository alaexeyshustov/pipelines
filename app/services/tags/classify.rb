class Tags::Classify
  Result = Data.define(:status, :error) { include ServiceResult }

  def self.call(item, force: false)
    new(item, force:).call
  end

  def initialize(item, force:)
    @item = item
    @force = force
  end

  def call
    return Result.new(status: "skipped", error: nil) unless due?

    error = Tags::Classifier.call(@item).error
    return Result.new(status: mark("failed"), error:) if error

    Result.new(status: mark(@item.taggings.exists? ? "tagged" : "untagged"), error: nil)
  end

  private

  def mark(status)
    @item.update!(classification_status: status)
    status
  end

  def due?
    @force || @item.pending? || @item.failed?
  end
end

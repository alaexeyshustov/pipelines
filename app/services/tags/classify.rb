# Classifies one Email or Document with Tags::Classifier and records the outcome in its +classification_status+.
#
# Only a pending or failed record is classified; a tagged or untagged one is skipped (no LLM call) unless +force:+ is
# set, which classifies it again (Tags::Classifier then replaces only its llm taggings). After a successful run the
# status is "tagged" when the record has any tagging, manual ones included, otherwise "untagged".
#
# A classifier failure (a RubyLLM::Error or a transport error, see Tags::Classifier) marks the record "failed" and is
# returned as the Result's error; a job re-raises a transport error to reach its retry_on.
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

require "rails_helper"
require_relative "context"

RSpec.describe Evals::Support::Context do
  let(:contexts) { Rails.root.join("evals/documents").children.select(&:directory?).map { described_class.new(_1) } }

  def values(value)
    value.is_a?(Hash) || value.is_a?(Array) ? Array(value.is_a?(Hash) ? value.values : value).flat_map { values(_1) } : [ value ]
  end

  it "builds one case per folder" do
    expect(contexts.map { _1.to_case.name }).to match_array(
      %w[dedup_cv_versions ocr_blanked_paragraph ocr_empty_scan tags_misleading_filename]
    )
  end

  it "keeps binary values and file references out of the case" do
    contexts.each do |context|
      kase = context.to_case
      strings = (values(kase.inputs) + values(kase.metadata)).grep(String)

      expect(strings).to all(satisfy { _1.valid_encoding? && !_1.include?("\0") })
      expect(strings & context.files).to be_empty
    end
  end

  it "keeps expected out of the case, readable from the context" do
    contexts.each do |context|
      expect(context.to_case.inputs).not_to have_key("expected")
      expect(context.to_case.to_h).not_to have_key(:expected_output)
    end
    expect(contexts.map(&:expected)).to all(be_a(Hash))
  end

  it "points only at fixture files that exist" do
    files = contexts.flat_map { |context| context.files.map { context.path(_1) } }

    expect(files).to include(satisfy { _1.basename.to_s == "scan.png" }, satisfy { _1.basename.to_s == "blank.pdf" })
    expect(files).to all(exist)
  end
end

FactoryBot.define do
  factory :document_extraction_failure, class: "Document::ExtractionFailure" do
    source { "drive" }
    sequence(:source_key) { |n| "drive-file-#{n}" }
    version { "md5-1" }
    filename { "cv.pdf" }
    error_class { "RubyLLM::Error" }
    message { "ocr down" }
    permanent { false }
    attempts { 1 }

    trait :permanent do
      error_class { "Document::TextExtractor::Empty" }
      message { "No text extracted from cv.pdf (empty or whitespace only)" }
      permanent { true }
    end

    trait :email_attachment do
      source { "email_attachment" }
      sequence(:source_key) { |n| "gmail:m#{n}:cv.pdf:10" }
      version { nil }
    end
  end
end

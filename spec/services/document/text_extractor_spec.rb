require "rails_helper"

RSpec.describe Document::TextExtractor do
  def extract(**) = described_class.call(**).text

  # The Unsupported error of a failed extraction (its text is nil).
  def unsupported(**)
    result = described_class.call(**)
    expect(result).to have_attributes(failure?: true, text: nil, error: an_instance_of(Document::TextExtractor::Unsupported))
    result.error
  end

  def stub_ocr(pages: [ { "index" => 0, "markdown" => "# Page one" }, { "index" => 1, "markdown" => "Page two" } ],
               model: "mistral-ocr-latest", usage_info: nil)
    stub_request(:post, "https://api.mistral.ai/v1/ocr").to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: { model:, pages:, usage_info: }.compact.to_json
    )
  end

  def docx_without_text = docx([])

  def docx(paragraphs)
    body = paragraphs.map { |t| "<w:p><w:r><w:t>#{t}</w:t></w:r></w:p>" }.join
    xml = %(<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>#{body}</w:body></w:document>)
    Zip::OutputStream.write_buffer { |zip| zip.put_next_entry("word/document.xml"); zip.write(xml) }.string
  end

  it "OCRs a pdf as a document_url data URL and joins the page markdown" do
    stub = stub_ocr
    text = extract(data: "%PDF-1.4", mime_type: "application/pdf", filename: "cv.pdf")

    expect(text).to eq("# Page one\n\nPage two")
    expect(stub.with { |r|
      body = JSON.parse(r.body)
      body["model"] == "mistral-ocr-latest" && body.dig("document", "type") == "document_url" &&
        body.dig("document", "document_url").start_with?("data:application/pdf;base64,")
    }).to have_been_requested
  end

  it "OCRs an image as an image_url" do
    stub = stub_ocr(pages: [ { "index" => 0, "markdown" => "scan" } ])
    text = extract(data: "\x89PNG".b, mime_type: "image/png", filename: "scan.png")

    expect(text).to eq("scan")
    expect(stub.with { |r| JSON.parse(r.body).dig("document", "type") == "image_url" }).to have_been_requested
  end

  it "extracts docx paragraphs locally without calling OCR" do
    text = extract(data: docx([ "Hello", "World &amp; co" ]), filename: "a.docx",
                                mime_type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document")

    expect(text).to eq("Hello\n\nWorld & co")
    expect(WebMock).not_to have_requested(:post, "https://api.mistral.ai/v1/ocr")
  end

  it "passes text/plain through" do
    expect(extract(data: "just text", mime_type: "text/plain", filename: "n.txt")).to eq("just text")
  end

  it "returns an Unsupported failure for other types" do
    expect(unsupported(data: "x", mime_type: "application/zip", filename: "a.zip").message).to eq('Cannot extract text from "application/zip"')
  end

  it "has no error on success" do
    expect(described_class.call(data: "x", mime_type: "text/plain", filename: "n.txt")).to have_attributes(success?: true, error: nil)
  end

  it "returns an OCR provider error as the failure" do
    stub_request(:post, "https://api.mistral.ai/v1/ocr").to_return(status: 400, body: { message: "bad" }.to_json)
    result = described_class.call(data: "%PDF-1.4", mime_type: "application/pdf", filename: "cv.pdf")
    expect(result).to have_attributes(text: nil, error: a_kind_of(RubyLLM::Error))
  end

  it "returns an unreadable docx as an Unsupported failure" do
    expect(unsupported(data: "not a zip", mime_type: described_class::DOCX, filename: "a.docx").message).to start_with("Unreadable docx: ")
  end

  it "raises a missing-file error outside docx extraction instead of calling it an unreadable docx" do
    allow(RubyLLM).to receive(:ocr).and_raise(Errno::ENOENT, "tmp")
    expect { described_class.call(data: "%PDF-1.4", mime_type: "application/pdf", filename: "cv.pdf") }.to raise_error(Errno::ENOENT)
  end

  it "returns a docx without word/document.xml as an Unsupported failure" do
    data = Zip::OutputStream.write_buffer { |zip| zip.put_next_entry("other.xml"); zip.write("<x/>") }.string
    expect(unsupported(data:, mime_type: described_class::DOCX, filename: "a.docx").message).to eq("Unreadable docx: no word/document.xml")
  end

  it "infers a generic application/octet-stream type from the filename" do
    stub_ocr(pages: [ { "index" => 0, "markdown" => "scan" } ])

    expect(extract(data: "%PDF-1.4", mime_type: "application/octet-stream", filename: "cv.pdf")).to eq("scan")
    expect(extract(data: docx([ "Hello" ]), mime_type: "application/octet-stream", filename: "a.docx")).to eq("Hello")
  end

  it "stays unsupported when a generic type has no recognisable extension" do
    expect(unsupported(data: "x", mime_type: "application/octet-stream", filename: "blob").message).to start_with("Cannot extract text from")
  end

  it "does not send unsupported image formats (svg, heic) to OCR" do
    stub = stub_ocr
    unsupported(data: "<svg/>", mime_type: "image/svg+xml", filename: "a.svg")
    expect(stub).not_to have_been_requested
  end

  it "OCRs every raster format Mistral accepts" do
    stub_ocr
    types = %w[image/png image/jpeg image/webp image/gif image/avif image/bmp image/tiff]
    expect(types.map { |type| extract(data: "x", mime_type: type, filename: "a") }).to all(eq("# Page one\n\nPage two"))
  end

  it "refuses files above the OCR size limit without calling OCR" do
    stub = stub_ocr
    stub_const("#{described_class}::MAX_OCR_BYTES", 4)
    expect(unsupported(data: "%PDF-1.4", mime_type: "application/pdf", filename: "big.pdf").message).to eq("File too large to OCR (8 bytes)")
    expect(stub).not_to have_been_requested
  end

  it "refuses a docx whose word/document.xml declares a size above the limit" do
    stub_const("#{described_class}::MAX_DOCX_XML_BYTES", 10)
    expect(unsupported(data: docx([ "Hello World, long enough" ]), mime_type: described_class::DOCX, filename: "a.docx").message)
      .to match(/\Adocx text too large \(\d+ bytes\)\z/)
  end

  # Rewrites the uncompressed-size field of the local file header and the central directory entry.
  def with_forged_docx_size(data, size)
    forged = data.dup
    { "PK\x03\x04".b => 22, "PK\x01\x02".b => 24 }.each do |signature, field|
      forged[forged.index(signature) + field, 4] = [ size ].pack("V")
    end
    forged
  end

  it "refuses a docx whose real inflated size exceeds the limit while the zip header claims a small size" do
    stub_const("#{described_class}::MAX_DOCX_XML_BYTES", 1000)
    xml = %(<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>#{'<w:p/>' * 2000}</w:body></w:document>)
    data = Zip::OutputStream.write_buffer { |zip| zip.put_next_entry("word/document.xml"); zip.write(xml) }.string

    # rubyzip >= 3.9 stops inflating at the header's size (GHSA-fmhr-2h97-2qjq), before our own limit is reached.
    expect(unsupported(data: with_forged_docx_size(data, 10), mime_type: described_class::DOCX, filename: "a.docx").message)
      .to eq("Unreadable docx: Entry 'word/document.xml' should be 10B, but is larger when inflated.")
  end

  it "separates text across line breaks, tabs and paragraphs in docx" do
    xml = %(<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>) +
          %(<w:p><w:r><w:t>One</w:t><w:br/><w:t>Two</w:t><w:tab/><w:t>Three</w:t></w:r></w:p><w:p><w:r><w:t>Four</w:t></w:r></w:p></w:body></w:document>)
    data = Zip::OutputStream.write_buffer { |zip| zip.put_next_entry("word/document.xml"); zip.write(xml) }.string

    expect(extract(data:, mime_type: described_class::DOCX, filename: "a.docx")).to eq("One\nTwo\tThree\n\nFour")
  end

  describe "page count and model" do
    it "returns the page count and model from Mistral's usage_info", :aggregate_failures do
      stub_ocr(model: "mistral-ocr-2512", usage_info: { pages_processed: 2 })

      result = described_class.call(data: "%PDF-1.4", mime_type: "application/pdf", filename: "cv.pdf")

      expect(result).to have_attributes(success?: true, pages: 2, model: "mistral-ocr-2512")
    end

    it "has no page count when usage_info is missing" do
      stub_ocr

      result = described_class.call(data: "%PDF-1.4", mime_type: "application/pdf", filename: "cv.pdf")

      expect(result).to have_attributes(pages: nil, model: "mistral-ocr-latest")
    end

    it "has no page count or model for docx and text/plain", :aggregate_failures do
      docx_result = described_class.call(data: docx([ "Hello" ]), mime_type: described_class::DOCX, filename: "a.docx")
      text_result = described_class.call(data: "just text", mime_type: "text/plain", filename: "n.txt")

      expect(docx_result).to have_attributes(success?: true, pages: nil, model: nil)
      expect(text_result).to have_attributes(success?: true, pages: nil, model: nil)
    end
  end

  describe "text that is empty" do
    def empty_failure(**)
      result = described_class.call(**)
      expect(result).to have_attributes(failure?: true, text: nil, pages: nil, model: nil, error: an_instance_of(described_class::Empty))
      result.error
    end

    it "returns an Empty failure for blank or whitespace-only OCR markdown", :aggregate_failures do
      stub_ocr(pages: [ { "index" => 0, "markdown" => "" }, { "index" => 1, "markdown" => " \n" } ], usage_info: { pages_processed: 2 })

      error = empty_failure(data: "%PDF-1.4", mime_type: "application/pdf", filename: "scan.pdf")

      expect(error.message).to match(/empty|no text/i)
    end

    it "returns Empty for a docx without text" do
      expect(empty_failure(data: docx_without_text, mime_type: described_class::DOCX, filename: "a.docx").message).to match(/empty|no text/i)
    end

    it "returns Empty for blank text/plain" do
      expect(empty_failure(data: "  \n", mime_type: "text/plain", filename: "n.txt").message).to match(/empty|no text/i)
    end
  end

  describe "which errors are permanent" do
    it "makes Empty and Unsupported Unextractable", :aggregate_failures do
      expect(described_class::Empty).to be < described_class::Unextractable
      expect(described_class::Unsupported).to be < described_class::Unextractable
      expect(described_class::Unextractable).to be < StandardError
    end

    it "does not make an OCR provider error Unextractable" do
      stub_request(:post, "https://api.mistral.ai/v1/ocr").to_return(status: 400, body: { message: "bad" }.to_json)

      error = described_class.call(data: "%PDF-1.4", mime_type: "application/pdf", filename: "cv.pdf").error

      expect(error).to be_a(RubyLLM::Error)
      expect(error).not_to be_a(described_class::Unextractable)
    end
  end
end

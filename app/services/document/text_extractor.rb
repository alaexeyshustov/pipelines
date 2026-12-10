require "zip"

# Turns a file's bytes into markdown text; shared by email attachments and Drive files.
#
#   Document::TextExtractor.call(data: bytes, mime_type: "application/pdf", filename: "cv.pdf").text  # => "# CV ..."
#
# PDFs and images go through Mistral OCR (RubyLLM.ocr, key from MISTRAL_API_KEY); docx is read locally from
# word/document.xml; text/plain passes through. A generic application/octet-stream type is
# inferred from the filename (Document::FileType). Anything else, an oversized or unreadable file, and an OCR provider
# or transport error are returned as the Result's error (Unsupported for the first ones), with nil text.
class Document::TextExtractor
  Result = Data.define(:text, :error) { include ServiceResult }
  OCR_ERRORS = [ RubyLLM::Error, *ApplicationJob::TRANSPORT_ERRORS ].freeze

  class Unsupported < StandardError; end

  DOCX = Document::FileType::DOCX
  OCR_MODEL = "mistral-ocr-latest".freeze
  DOCX_XML = "word/document.xml".freeze
  WHITESPACE_NODES = { "br" => "\n", "tab" => "\t" }.freeze
  MAX_OCR_BYTES = 20 * 1024 * 1024
  MAX_DOCX_XML_BYTES = 20 * 1024 * 1024
  WORD_NS = { "w" => "http://schemas.openxmlformats.org/wordprocessingml/2006/main" }.freeze

  def self.call(data:, mime_type:, filename:)
    new(data:, mime_type:, filename:).call
  end

  def initialize(data:, mime_type:, filename:)
    @data = data
    @mime_type = Document::FileType.resolve(mime_type, filename)
    @filename = filename
  end

  def call
    return failure(Unsupported.new("Cannot extract text from #{@mime_type.inspect}")) unless Document::FileType.supported?(@mime_type)

    text = extract
    text.is_a?(Unsupported) ? failure(text) : Result.new(text:, error: nil)
  rescue Zip::Error, Errno::ENOENT => error
    failure(Unsupported.new("Unreadable docx: #{error.message}"))
  rescue *OCR_ERRORS => error
    failure(error)
  end

  private

  def failure(error) = Result.new(text: nil, error:)

  # The text, or Unsupported for a file this class refuses.
  def extract
    case @mime_type
    when "text/plain" then @data.dup.force_encoding(Encoding::UTF_8).scrub
    when DOCX then docx_text
    else ocr_text
    end
  end

  def ocr_text
    return Unsupported.new("File too large to OCR (#{@data.bytesize} bytes)") if @data.bytesize > MAX_OCR_BYTES

    attachment = RubyLLM::Attachment.new(StringIO.new(@data), filename: @filename)
    RubyLLM.ocr(attachment, model: OCR_MODEL, provider: :mistral, assume_model_exists: true).markdown
  end

  def docx_text
    xml = docx_xml
    return xml if xml.is_a?(Unsupported)

    Nokogiri::XML(xml).xpath("//w:p", WORD_NS).map { |paragraph| paragraph_text(paragraph) }.reject(&:empty?).join("\n\n")
  end

  # word/document.xml, or Unsupported when it is missing or too large. Zip::Error for a file that is no zip.
  def docx_xml
    xml = "" # : String | Unsupported
    Zip::File.open_buffer(StringIO.new(@data)) { |zip| xml = read_docx_xml(zip) }
    xml
  end

  def read_docx_xml(zip)
    entry = zip.find_entry(DOCX_XML)
    return Unsupported.new("Unreadable docx: no #{DOCX_XML}") unless entry
    return Unsupported.new("docx text too large (#{entry.size} bytes)") if entry.size > MAX_DOCX_XML_BYTES

    xml = entry.get_input_stream.read(MAX_DOCX_XML_BYTES + 1).to_s
    xml.bytesize > MAX_DOCX_XML_BYTES ? Unsupported.new("docx text too large (over #{MAX_DOCX_XML_BYTES} bytes)") : xml
  end

  # Text runs in document order, with <w:br/> as a newline and <w:tab/> as a tab.
  def paragraph_text(paragraph)
    paragraph.xpath(".//w:t | .//w:br | .//w:tab", WORD_NS).map do |node|
      WHITESPACE_NODES.fetch(node.name) { node.text }
    end.join
  end
end

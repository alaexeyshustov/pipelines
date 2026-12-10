# Fetches a Document's original file live from its source (Gmail or Yahoo attachment, or Drive file) via +source_ref+.
#
#   file = Document::Download.call(document)  # => Result(data:, filename:, mime_type:, error: nil)
#
# A source it cannot read is returned as an Unsupported error, and any error of the source (adapter, Drive, a missing
# +source_ref+ key) as itself, with the other members nil.
class Document::Download
  Result = Data.define(:data, :filename, :mime_type, :error) { include ServiceResult }

  class Unsupported < StandardError; end

  def self.call(document)
    new(document).call
  end

  def initialize(document)
    @document = document
  end

  def call
    ref = @document.source_ref
    case ref["provider"]
    when Emails::GMAIL, Emails::YAHOO then from_email(ref)
    when Document::DRIVE_REF_PROVIDER then from_drive(ref)
    else failure(Unsupported.new("Cannot download from #{ref['provider'].inspect}"))
    end
  rescue StandardError => error
    failure(error)
  end

  private

  def failure(error) = Result.new(data: nil, filename: nil, mime_type: nil, error:)

  def from_email(ref)
    data = Emails.attachment(ref.fetch("provider").to_s, ref.fetch("message_id").to_s, ref.fetch("attachment_id").to_s)
    Result.new(data:, filename: filename(@document.title, @document.mime_type), mime_type: @document.mime_type, error: nil)
  end

  def from_drive(ref)
    file = Emails::Adapters::DriveFileFetcher.from_env.fetch(ref.fetch("drive_file_id").to_s)
    Result.new(data: file.data, filename: filename(file.filename, file.mime_type), mime_type: file.mime_type, error: nil)
  end

  def filename(name, mime_type)
    return name unless ::File.extname(name).empty?

    extension = Rack::Mime::MIME_TYPES.key(mime_type.to_s)
    "#{name}#{extension}"
  end
end

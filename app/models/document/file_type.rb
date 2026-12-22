class Document::FileType
  DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document".freeze
  # Raster formats the Mistral OCR API accepts as images.
  IMAGES = %w[image/png image/jpeg image/webp image/gif image/avif image/bmp image/tiff].freeze
  GENERIC = [ "application/octet-stream", "binary/octet-stream" ].freeze

  # Mail clients and Drive often send application/octet-stream; fall back to extension inference.
  def self.resolve(mime_type, filename)
    return mime_type unless mime_type.blank? || GENERIC.include?(mime_type)

    inferred = Marcel::MimeType.for(name: filename.to_s)
    GENERIC.include?(inferred) ? mime_type : inferred
  end

  def self.supported?(mime_type)
    [ DOCX, "text/plain", "application/pdf", *IMAGES ].include?(mime_type)
  end
end

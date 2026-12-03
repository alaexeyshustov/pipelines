require "rails_helper"

RSpec.describe Emails::Adapters::GmailAttachmentReader do
  subject(:reader) { described_class.new(service) }

  let(:service) { Google::Apis::GmailV1::GmailService.new }
  let(:json) { { "Content-Type" => "application/json" } }
  let(:base_url) { GmailHelpers::GMAIL_BASE_URL }
  let(:payload) { part(filename: "", mime: "multipart/mixed", parts: [ part(filename: "cv.pdf", mime: "application/pdf", attachment_id: "att1", size: 1234) ]) }

  def part(filename:, mime:, attachment_id: nil, size: 10, parts: nil, disposition: nil, headers: nil)
    headers ||= disposition && [ { name: "Content-Disposition", value: disposition } ]
    { filename: filename, mimeType: mime, body: { attachmentId: attachment_id, size: size }.compact, parts: parts,
      headers: headers }.compact
  end

  def stub_message(id: "msg1", status: 200, body: { id: id, payload: payload })
    stub_request(:get, %r{#{base_url}/messages/#{id}\?format=full})
      .to_return(status: status, headers: json, body: body.to_json)
  end

  describe "#data" do
    def stub_attachment(message_id: "msg1", attachment_id: "att1", body: { size: 5, data: Base64.urlsafe_encode64("%PDF-") })
      stub_request(:get, "#{base_url}/messages/#{message_id}/attachments/#{attachment_id}")
        .to_return(status: 200, headers: json, body: body.to_json)
    end

    it "returns the decoded attachment bytes" do
      stub_attachment

      expect(reader.data("msg1", "att1")).to eq("%PDF-")
    end

    it "decodes binary bytes" do
      bytes = [ 0, 255, 128, 10 ].pack("C*")
      stub_attachment(body: { size: 4, data: Base64.urlsafe_encode64(bytes) })

      expect(reader.data("msg1", "att1").bytes).to eq([ 0, 255, 128, 10 ])
    end

    it "returns an empty string for an attachment without data" do
      stub_attachment(body: { size: 0 })

      expect(reader.data("msg1", "att1")).to eq("")
    end

    it "requests the attachment of the signed-in user, converting the ids to strings" do
      allow(service).to receive(:get_user_message_attachment).and_return(nil)

      expect { reader.data(:msg1, :att1) }.to raise_error(RuntimeError)
      expect(service).to have_received(:get_user_message_attachment).with("me", "msg1", "att1")
    end

    it "raises, naming the attachment, when Gmail returns nothing" do
      allow(service).to receive(:get_user_message_attachment).and_return(nil)

      expect { reader.data("msg1", "att1") }.to raise_error(RuntimeError, "Attachment not found: att1")
    end
  end

  describe "#list" do
    it "lists attachment metadata with the part's id, filename, type and size" do
      stub_message

      expect(reader.list("msg1")).to eq([ { id: "att1", filename: "cv.pdf", mime_type: "application/pdf", size: 1234 } ])
    end

    it "asks for the full format of the signed-in user's message, converting the id to a string" do
      allow(service).to receive(:get_user_message).and_return(nil)

      expect { reader.list(:msg1) }.to raise_error(RuntimeError)
      expect(service).to have_received(:get_user_message).with("me", "msg1", format: "full")
    end

    it "raises, naming the message, when Gmail returns nothing" do
      allow(service).to receive(:get_user_message).and_return(nil)

      expect { reader.list("msg1") }.to raise_error(RuntimeError, "Message not found: msg1")
    end

    context "with nested parts" do
      let(:payload) do
        part(filename: "", mime: "multipart/mixed", parts: [
          part(filename: "", mime: "text/plain"),
          part(filename: "a.pdf", mime: "application/pdf", attachment_id: "a1", size: 1),
          part(filename: "", mime: "multipart/related", parts: [
            part(filename: "b.png", mime: "image/png", attachment_id: "b1", size: 5),
            part(filename: "c.png", mime: "image/png", attachment_id: "c1", size: 6)
          ]),
          part(filename: "d.txt", mime: "text/plain", attachment_id: "d1", size: 7)
        ])
      end

      it "lists them in document order, depth first" do
        stub_message

        expect(reader.list("msg1").pluck(:id, :filename)).to eq([ %w[a1 a.pdf], %w[b1 b.png], %w[c1 c.png], %w[d1 d.txt] ])
      end
    end

    it "lists the top-level part itself when it is an attachment" do
      stub_message(body: { id: "msg1", payload: part(filename: "scan.pdf", mime: "application/pdf", attachment_id: "x", size: 3) })

      expect(reader.list("msg1")).to eq([ { id: "x", filename: "scan.pdf", mime_type: "application/pdf", size: 3 } ])
    end

    it "lists nothing for a message without attachments" do
      stub_message(body: { id: "msg1", payload: part(filename: "", mime: "text/plain") })

      expect(reader.list("msg1")).to eq([])
    end

    it "skips a part with a filename but no attachment id (inline body)" do
      stub_message(body: { id: "msg1", payload: part(filename: "note.txt", mime: "text/plain") })

      expect(reader.list("msg1")).to eq([])
    end

    it "skips a part with an attachment id but no filename" do
      stub_message(body: { id: "msg1", payload: part(filename: "", mime: "image/png", attachment_id: "x") })

      expect(reader.list("msg1")).to eq([])
    end

    it "skips a part without a filename at all" do
      stub_message(body: { id: "msg1", payload: { mimeType: "image/png", body: { attachmentId: "x", size: 1 } } })

      expect(reader.list("msg1")).to eq([])
    end

    it "ignores a header without a name" do
      headers = [ { value: "inline" } ]
      stub_message(body: { id: "msg1", payload: part(filename: "a.pdf", mime: "application/pdf", attachment_id: "x", headers: headers) })

      expect(reader.list("msg1").pluck(:id)).to eq(%w[x])
    end

    it "skips a part without a body" do
      stub_message(body: { id: "msg1", payload: { filename: "x.pdf", mimeType: "application/pdf" } })

      expect(reader.list("msg1")).to eq([])
    end

    it "reports a missing size as 0" do
      stub_message(body: { id: "msg1", payload: { filename: "x.pdf", mimeType: "application/pdf", body: { attachmentId: "x" } } })

      expect(reader.list("msg1")).to eq([ { id: "x", filename: "x.pdf", mime_type: "application/pdf", size: 0 } ])
    end

    it "reports a missing mime type as an empty string" do
      stub_message(body: { id: "msg1", payload: { filename: "x.bin", body: { attachmentId: "x", size: 1 } } })

      expect(reader.list("msg1")).to eq([ { id: "x", filename: "x.bin", mime_type: "", size: 1 } ])
    end

    it "keeps parts sent as an attachment" do
      stub_message(body: { id: "msg1", payload: part(filename: "cv.pdf", mime: "application/pdf", attachment_id: "x", disposition: "attachment; filename=\"cv.pdf\"") })

      expect(reader.list("msg1").pluck(:id)).to eq(%w[x])
    end

    context "with inline parts such as signature logos" do
      let(:payload) do
        part(filename: "", mime: "multipart/mixed", parts: [
          part(filename: "cv.pdf", mime: "application/pdf", attachment_id: "att1", disposition: "attachment; filename=\"cv.pdf\""),
          part(filename: "image001.png", mime: "image/png", attachment_id: "att2", disposition: "inline; filename=\"image001.png\""),
          part(filename: "image002.png", mime: "image/png", attachment_id: "att3", disposition: "Inline"),
          part(filename: "image003.png", mime: "image/png", attachment_id: "att4", disposition: "  INLINE ; filename=x")
        ])
      end

      it "skips parts whose Content-Disposition is inline, whatever the case or spacing" do
        stub_message

        expect(reader.list("msg1").pluck(:id)).to eq(%w[att1])
      end
    end

    it "finds the Content-Disposition header whatever its case" do
      headers = [ { name: "Content-Type", value: "image/png" }, { name: "content-disposition", value: "inline" } ]
      stub_message(body: { id: "msg1", payload: part(filename: "logo.png", mime: "image/png", attachment_id: "x", headers: headers) })

      expect(reader.list("msg1")).to eq([])
    end

    it "keeps a part whose Content-Disposition only mentions inline later in the value" do
      stub_message(body: { id: "msg1", payload: part(filename: "a.pdf", mime: "application/pdf", attachment_id: "x", disposition: "attachment; note=inline") })

      expect(reader.list("msg1").pluck(:id)).to eq(%w[x])
    end

    it "keeps a part whose other headers mention inline" do
      headers = [ { name: "X-Note", value: "inline" } ]
      stub_message(body: { id: "msg1", payload: part(filename: "a.pdf", mime: "application/pdf", attachment_id: "x", headers: headers) })

      expect(reader.list("msg1").pluck(:id)).to eq(%w[x])
    end

    it "keeps a part whose Content-Disposition has no value" do
      headers = [ { name: "Content-Disposition" } ]
      stub_message(body: { id: "msg1", payload: part(filename: "a.pdf", mime: "application/pdf", attachment_id: "x", headers: headers) })

      expect(reader.list("msg1").pluck(:id)).to eq(%w[x])
    end
  end
end

require "rails_helper"

RSpec.describe Emails, ".attachments" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the message id to the adapter" do
    adapter = stub_gmail_adapter(attachments: [ { filename: "cv.pdf" } ])

    expect(described_class.attachments("gmail", "m1")).to eq([ { filename: "cv.pdf" } ])
    expect(adapter).to have_received(:attachments).with("m1")
  end
end

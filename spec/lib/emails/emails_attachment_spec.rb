require "rails_helper"

RSpec.describe Emails, ".attachment" do
  include EmailAdapterHelpers

  after { described_class.configure }

  it "passes the message and attachment ids to the adapter" do
    adapter = stub_gmail_adapter(attachment: { filename: "cv.pdf" })

    expect(described_class.attachment("gmail", "m1", "a1")).to eq(filename: "cv.pdf")
    expect(adapter).to have_received(:attachment).with("m1", "a1")
  end
end

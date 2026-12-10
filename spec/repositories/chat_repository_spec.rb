require "rails_helper"

RSpec.describe ChatRepository do
  it "creates a chat" do
    expect { described_class.create }.to change(Chat, :count).by(1)
    expect(described_class.create).to be_a(Chat).and be_persisted
  end
end

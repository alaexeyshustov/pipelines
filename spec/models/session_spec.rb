require "rails_helper"

RSpec.describe Session do
  it "has a valid factory" do
    expect(build(:session)).to be_valid
  end

  it "is invalid without a user" do
    expect(build(:session, user: nil)).not_to be_valid
  end
end

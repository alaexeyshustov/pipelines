require "rails_helper"

RSpec.describe Email, "#embedding_parts" do
  it "is the subject followed by the body" do
    email = build(:email, subject: "Interview invite", body: "See you on Monday.", html_body: nil)

    expect(email.embedding_parts).to eq([ "Interview invite", "See you on Monday." ])
  end

  it "has exactly two parts" do
    expect(build(:email).embedding_parts.size).to eq(2)
  end

  it "prefers the plain body over the HTML one" do
    email = build(:email, subject: "S", body: "plain", html_body: "<p>html</p>")

    expect(email.embedding_parts.last).to eq("plain")
  end

  it "falls back to the text of the HTML body when the body is blank" do
    email = build(:email, subject: "S", body: "  ", html_body: "<p>Hello&nbsp;there</p>")

    expect(email.embedding_parts).to eq([ "S", "Hello there" ])
  end

  it "keeps a nil subject in place" do
    email = build(:email, subject: nil, body: "text", html_body: nil)

    expect(email.embedding_parts).to eq([ nil, "text" ])
  end

  it "drops quoted replies and the signature from the body part" do
    email = build(:email, subject: "Re: plan", body: "Confirmed.\n> older\n-- \nJane", html_body: nil)

    expect(email.embedding_parts).to eq([ "Re: plan", "Confirmed.\n" ])
  end

  it "has an empty body part for an email without any body" do
    email = build(:email, subject: "S", body: nil, html_body: nil)

    expect(email.embedding_parts).to eq([ "S", "" ])
  end
end

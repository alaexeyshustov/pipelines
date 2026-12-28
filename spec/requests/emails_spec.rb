require "rails_helper"

RSpec.describe "Emails" do
  describe "GET /emails" do
    it "lists one row per email with its subject, provider, date and classification status" do
      email = create(:email, subject: "Interview invitation", provider: "yahoo", date: Time.zone.local(2026, 11, 3, 9, 15),
                             classification_status: :untagged)

      get emails_path

      row = Nokogiri::HTML(response.body).at_css("tbody tr")
      expect(row.css("td").map { |cell| cell.text.strip }).to eq([ "Interview invitation", "yahoo", "2026-11-03", "untagged" ])
      expect(row.at_css("a")["href"]).to eq(email_path(email))
    end

    it "shows a placeholder for an email without a subject" do
      create(:email, subject: nil)

      get emails_path

      expect(response.body).to include("(no subject)")
    end

    it "lists the newest email first" do
      create(:email, subject: "Older", date: 2.days.ago)
      create(:email, subject: "Newer", date: 1.day.ago)

      get emails_path

      expect(response.body.index("Newer")).to be < response.body.index("Older")
    end

    it "renders pagination when there is more than one page" do
      create_list(:email, 25)

      get emails_path

      expect(response.body).to include('aria-label="Pagination"', "page=2")
    end

    it "says so when there are no emails" do
      get emails_path

      expect(response).to be_successful
      expect(response.body).to include("No emails yet.")
      expect(response.body).not_to include("<table")
    end
  end
end

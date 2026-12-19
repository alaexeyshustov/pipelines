require "rails_helper"

RSpec.describe "Evaluation navigation" do
  def sidebar_link(label)
    find("[data-testid='sidebar'] details[open] [data-testid='sidebar-item']", text: /\A#{label}\z/)
  end

  def active_items
    page.all("[data-testid='sidebar-item'].font-medium").map { |a| a.text.strip }
  end

  def open_sections
    page.all("[data-testid='sidebar'] details[open] summary").map { |s| s.text.strip }
  end

  {
    "Dashboard" => "/evaluation",
    "Experiments" => "/evaluation/experiments",
    "Metrics" => "/evaluation/metrics",
    "Prompts" => "/evaluation/prompts"
  }.each do |label, path|
    it "reaches #{label} from the sidebar and marks only it active", :aggregate_failures do
      visit label == "Dashboard" ? evaluation_prompts_path : evaluation_root_path
      expect(page).to have_css("[data-testid='sidebar'] details[open] summary", text: "Evaluation")
      sidebar_link(label).click

      expect(page).to have_current_path(path)
      expect(open_sections).to eq([ "Evaluation" ])
      expect(active_items).to eq([ label ])
    end
  end
end

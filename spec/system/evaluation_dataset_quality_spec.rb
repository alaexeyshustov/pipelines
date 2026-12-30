require "rails_helper"

RSpec.describe "Evaluation dataset quality page" do
  let!(:dataset) { create(:evaluation_dataset, name: "Gate cases", agent_name: nil) }

  before { create(:evaluation_dataset_sample, dataset: dataset) }

  it "recomputes the report from the dataset page", :aggregate_failures do
    visit evaluation_datasets_path
    click_link "Gate cases"

    expect(page).to have_content("Not computed")
    click_button "Recompute"

    expect(page).to have_current_path(evaluation_dataset_path(dataset))
    expect(page).to have_content("Quality check queued")
    expect(page).to have_no_content("Not computed")
    expect(page).to have_content("Validity")
  end
end

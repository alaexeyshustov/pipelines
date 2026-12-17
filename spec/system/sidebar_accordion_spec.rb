require "rails_helper"

# Regression for GH #180: opening a second sidebar section closed every section,
# because the accordion's toggle handler also reacted to the close events it caused.
RSpec.describe "Sidebar accordion", :js do
  def open_sections
    page.all("[data-testid='sidebar'] details", visible: :all).filter_map do |details|
      details.find("summary", visible: :all).text(:all).strip if details.evaluate_script("this.open")
    end
  end

  def toggle_section(label)
    find("[data-testid='sidebar'] summary", text: /\A#{label}\z/i).click
  end

  def expect_only_open(label)
    expect(page).to have_css("[data-testid='sidebar'] details[open]", count: 1)
    expect(open_sections.map(&:downcase)).to eq([ label.downcase ])
  end

  it "leaves only the clicked section open when another section is open server-side" do
    visit chats_path
    expect(page).to have_css("[data-testid='sidebar'] details[open] summary", text: /llm/i)

    toggle_section("Orchestration")

    expect_only_open("Orchestration")
  end

  it "leaves only the second section open after opening two sections in a row" do
    visit root_path
    expect(page).to have_no_css("[data-testid='sidebar'] details[open]")

    toggle_section("Mails")
    toggle_section("Settings")

    expect_only_open("Settings")
  end

  it "leaves only the clicked section open after navigating within the open section" do
    visit chats_path
    click_link "Models"
    expect(page).to have_current_path(/models/)
    expect(page).to have_css("[data-testid='sidebar'] details[open] summary", text: /llm/i)

    toggle_section("Settings")

    expect_only_open("Settings")
  end

  it "closes an open section when its summary is clicked" do
    visit chats_path
    expect(page).to have_css("[data-testid='sidebar'] details[open] summary", text: /llm/i)

    toggle_section("LLM")

    expect(page).to have_no_css("[data-testid='sidebar'] details[open]")
    expect(open_sections).to be_empty
  end

  it "keeps a section closed after it is opened and closed again" do
    visit root_path

    toggle_section("Mails")
    expect_only_open("Mails")
    toggle_section("Mails")

    expect(page).to have_no_css("[data-testid='sidebar'] details[open]")
  end

  it "opens the linked page when clicking a link in a newly expanded section" do
    visit root_path

    toggle_section("Settings")
    expect_only_open("Settings")
    link = first("[data-testid='sidebar'] details[open] [data-testid='sidebar-item']")
    href = link[:href]
    link.click

    expect(page).to have_current_path(href)
    expect(page).to have_css("[data-testid='sidebar'] details[open]", count: 1)
  end

  it "keeps accordion behaviour after a Turbo navigation to another section" do
    visit chats_path
    toggle_section("Settings")
    expect_only_open("Settings")
    link = first("[data-testid='sidebar'] details[open] [data-testid='sidebar-item']")
    href = link[:href]
    link.click
    expect(page).to have_current_path(href)

    toggle_section("Mails")

    expect_only_open("Mails")
  end
end

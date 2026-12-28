require "rails_helper"

RSpec.describe UI::LegacySidebarComponent, type: :component do
  subject(:rendered) { render_inline(component) }

  let(:component) { described_class.new(current_path: "/") }

  def group_for(label)
    rendered.css("details").find { |d| d.at_css("summary").text.strip == label }
  end

  it "renders a nav element" do
    expect(rendered.css("[data-testid='sidebar']")).to be_present
  end

  it "renders the brand link" do
    brand = rendered.css("[data-testid='sidebar-brand']").first
    expect(brand.text.strip).to include("Application Pipeline")
    expect(brand["href"]).to eq("/")
  end

  it "renders five accordion groups" do
    summaries = rendered.css("details summary")
    labels = summaries.map { |s| s.text.strip }
    expect(labels).to eq(%w[LLM Evaluation Mails Orchestration Settings])
  end

  it "renders LLM group links" do
    details = group_for("LLM")
    links = details.css("a").map { |a| a.text.strip }
    expect(links).to include("Chats", "Models", "Monitoring")
  end

  it "lists only Chats, Models and Monitoring in the LLM group" do
    labels = group_for("LLM").css("a[data-testid='sidebar-item']").map { |a| a.text.strip }

    expect(labels).to eq(%w[Chats Models Monitoring])
  end

  it "renders one nav link per tag page" do
    details = group_for("Mails")
    links = details.css("a").map { |a| a.text.strip }
    expect(links).to include(*Tag::NAMES.map(&:humanize))
  end

  it "renders Mails group links" do
    details = group_for("Mails")
    links = details.css("a").map { |a| a.text.strip }
    expect(links).to include("Interviews", "Tags", "Search", "Emails", "Documents")
  end

  it "renders Orchestration group links" do
    details = group_for("Orchestration")
    links = details.css("a").map { |a| a.text.strip }
    expect(links).to include("Pipelines", "Actions", "Agents", "Pipeline Runs")
  end

  it "renders Settings group with Email Connectors link" do
    details = group_for("Settings")
    links = details.css("a[data-testid='sidebar-item']").map { |a| a.text.strip }
    expect(links).to include("Email Connectors")
  end

  context "when current_path is in LLM group" do
    let(:component) { described_class.new(current_path: "/chats") }

    it "opens the LLM group" do
      llm_details = group_for("LLM")
      expect(llm_details["open"]).not_to be_nil
    end

    it "does not open other groups" do
      other_details = rendered.css("details").to_a.drop(1)
      other_details.each do |d|
        expect(d["open"]).to be_nil
      end
    end
  end

  context "when current_path is in Mails group" do
    let(:component) { described_class.new(current_path: "/interviews") }

    it "opens the Mails group" do
      mails_details = group_for("Mails")
      expect(mails_details["open"]).not_to be_nil
    end
  end

  context "when current_path exactly matches a nav item" do
    let(:component) { described_class.new(current_path: "/chats") }

    it "highlights the active item" do
      chats_link = rendered.css("[data-testid='sidebar-item']").find { |a| a.text.strip == "Chats" }
      expect(chats_link["class"]).to include("font-medium")
    end

    it "does not highlight inactive items" do
      inactive = rendered.css("[data-testid='sidebar-item']").reject { |a| a.text.strip == "Chats" }
      inactive.each do |link|
        expect(link["class"]).not_to include("font-medium")
      end
    end
  end

  context "when current_path is nested under a nav item" do
    let(:component) { described_class.new(current_path: "/jobs/failed") }

    it "opens the Settings group" do
      settings_details = group_for("Settings")
      expect(settings_details["open"]).not_to be_nil
    end

    it "highlights the parent Jobs item" do
      jobs_link = rendered.css("[data-testid='sidebar-item']").find { |a| a.text.strip == "Jobs" }
      expect(jobs_link["class"]).to include("font-medium")
    end
  end

  describe "Evaluation group" do
    def items_in(label)
      group_for(label).css("a[data-testid='sidebar-item']")
    end

    def active_labels
      rendered.css("[data-testid='sidebar-item']").select { |a| a["class"].include?("font-medium") }.map { |a| a.text.strip }
    end

    def open_group_labels
      rendered.css("details[open] summary").map { |s| s.text.strip }
    end

    it "links Dashboard, Experiments, Metrics and Prompts to the evaluation routes" do
      links = items_in("Evaluation").to_h { |a| [ a.text.strip, a["href"] ] }

      expect(links).to eq(
        "Dashboard" => "/evaluation",
        "Experiments" => "/evaluation/experiments",
        "Metrics" => "/evaluation/metrics",
        "Prompts" => "/evaluation/prompts"
      )
    end

    {
      "/evaluation" => "Dashboard",
      "/evaluation/experiments" => "Experiments",
      "/evaluation/experiments/1" => "Experiments",
      "/evaluation/experiments/new" => "Experiments",
      "/evaluation/metrics" => "Metrics",
      "/evaluation/metrics/1/edit" => "Metrics",
      "/evaluation/prompts" => "Prompts",
      "/evaluation/prompts/compare" => "Prompts",
      "/evaluation/prompts/1/diff" => "Prompts"
    }.each do |path, label|
      context "when current_path is #{path}" do
        let(:component) { described_class.new(current_path: path) }

        it "activates only #{label} and opens only the Evaluation group" do
          expect(active_labels).to eq([ label ])
          expect(open_group_labels).to eq([ "Evaluation" ])
        end
      end
    end

    context "when current_path is an evaluation page under no nav item" do
      let(:component) { described_class.new(current_path: "/evaluation/datasets/1") }

      it "opens only the Evaluation group and activates no item" do
        expect(open_group_labels).to eq([ "Evaluation" ])
        expect(active_labels).to be_empty
      end
    end

    context "when current_path is the evaluation root with a trailing slash" do
      let(:component) { described_class.new(current_path: "/evaluation/") }

      it "activates only Dashboard and opens only the Evaluation group" do
        expect(active_labels).to eq([ "Dashboard" ])
        expect(open_group_labels).to eq([ "Evaluation" ])
      end
    end

    context "when current_path is a non-evaluation page" do
      let(:component) { described_class.new(current_path: "/chats") }

      it "keeps the Evaluation group closed and inactive" do
        expect(open_group_labels).to eq([ "LLM" ])
        expect(active_labels).to eq([ "Chats" ])
      end
    end

    context "when current_path only looks like the evaluation prefix" do
      let(:component) { described_class.new(current_path: "/evaluationx") }

      it "keeps every group closed and every item inactive" do
        expect(open_group_labels).to be_empty
        expect(active_labels).to be_empty
      end
    end
  end

  context "with a signed in user" do
    let(:component) { described_class.new(current_path: "/", user: build(:user, email_address: "admin@example.com")) }

    it "shows the user's email" do
      expect(rendered.text).to include("admin@example.com")
    end

    it "renders a sign out button that deletes the session" do
      form = rendered.at_css("form[action='/session']")

      expect(form.at_css("input[name='_method'][value='delete']")).to be_present
      expect(form.at_css("button, input[type='submit']").then { |button| button.text.presence || button["value"] }).to eq("Sign out")
    end
  end

  context "without a user" do
    let(:component) { described_class.new(current_path: "/", user: nil) }

    it "shows neither an email nor a sign out button" do
      expect(rendered.text).not_to include("Sign out")
      expect(rendered.css("form[action='/session']")).to be_empty
    end
  end
end

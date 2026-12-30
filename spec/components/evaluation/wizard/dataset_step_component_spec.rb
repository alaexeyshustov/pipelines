require "rails_helper"

RSpec.describe Evaluation::Wizard::DatasetStepComponent, type: :component do
  subject(:rendered) { render_inline(described_class.new(form: build_form)) }

  let(:agent_name)  { "Emails::ClassifyAgent" }
  let!(:datasets)   { create_list(:evaluation_dataset, 2, agent_name: agent_name) }
  let(:draft_token) { "abc123" }

  def build_form(overrides = {})
    payload = {
      "agent_name" => overrides.fetch(:agent_name, agent_name),
      "dataset_id" => overrides.fetch(:selected_dataset_id, nil)
    }
    Evaluation::Wizard::Step3Form.new(
      draft_payload: payload,
      draft_token:   overrides.fetch(:draft_token, draft_token)
    )
  end

  it "renders dataset names as selectable options" do
    datasets.each { |d| expect(rendered.text).to include(d.name) }
  end

  it "marks selected dataset when selected_dataset_id provided" do
    selected = create(:evaluation_dataset, agent_name: agent_name)
    rendered = render_inline(described_class.new(form: build_form(selected_dataset_id: selected.id)))
    radio = rendered.css("input[type='radio'][value='#{selected.id}']").first
    expect(radio["checked"]).to be_present
  end

  it "renders no Resync button, dialog or form", :aggregate_failures do
    expect(rendered.text).not_to include("Resync")
    expect(rendered.css("dialog")).to be_empty
    expect(rendered.css("button[data-action='legacy-dialog#open']")).to be_empty
    expect(rendered.css("[data-controller~='resync']")).to be_empty
    expect(rendered.css("form[action*='resync']")).to be_empty
  end

  it "renders a synthetic dataset generation section" do
    expect(rendered.text).to include("Synthetic")
  end

  it "renders a Next button" do
    expect(rendered.css("button[type='submit']").text).to include("Next")
  end

  it "renders every count field with the Dataset sample limits and default" do
    fields = rendered.css("input[name$='[count]'], input[name='count']")

    limits = Evaluation::Dataset::SAMPLE_COUNT
    expected = { "min" => limits.min.to_s, "max" => limits.max.to_s, "value" => Evaluation::Dataset::DEFAULT_SAMPLE_COUNT.to_s }

    expect(fields.map { |f| f.attributes.slice(*expected.keys).transform_values(&:value) }).to all(eq(expected))
  end

  it "renders a single count field, for synthetic generation" do
    expect(rendered.css("input[type='number']").size).to eq(1)
  end

  it "tells the user to enter one hint per line", :aggregate_failures do
    field = rendered.css("textarea[name$='[hints]'], textarea[name='hints']").sole

    expect(field["placeholder"]).to match(/one (hint )?per line/i)
  end
end

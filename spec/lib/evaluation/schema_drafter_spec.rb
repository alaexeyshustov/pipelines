require "rails_helper"

RSpec.describe Evaluation::SchemaDrafter do
  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:instructions) { "You are an email classifier. Classify emails by subject." }
  let(:draft) { { "type" => "object", "required" => [ "emails" ], "properties" => { "emails" => { "type" => "array" } } } }
  let(:content) { JSON.generate(draft) }

  before { create(:orchestration_agent, name: agent_name, prompt: instructions) }

  def stub_http_reply
    stub_request(:post, %r{api\.openai\.com}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: {
        id: "cmpl-test", object: "chat.completion", model: "gpt-5.4",
        choices: [ { index: 0, message: { role: "assistant", content: content }, finish_reason: "stop" } ],
        usage: { prompt_tokens: 100, completion_tokens: 50, total_tokens: 150 }
      }.to_json
    )
  end

  describe ".call" do
    before { stub_replies content }

    it "returns the JSON schema object parsed from the reply" do
      expect(described_class.call(agent_name)).to eq(draft)
    end

    it "persists nothing" do
      expect { described_class.call(agent_name) }
        .to not_change(Orchestration::Agent, :count).and(not_change { Orchestration::Agent.find_by!(name: agent_name).input_schema })
    end

    it "raises ArgumentError when no prompt exists for the agent" do
      expect { described_class.call("NonExistentAgent") }.to raise_error(ArgumentError, /No prompt found/)
    end

    it "raises ArgumentError for a blank agent name" do
      expect { described_class.call("") }.to raise_error(ArgumentError, /agent_name must not be blank/)
    end

    context "when the reply is not JSON" do
      let(:content) { "not json" }

      it "raises ArgumentError" do
        expect { described_class.call(agent_name) }.to raise_error(ArgumentError, /invalid|JSON/i)
      end
    end

    context "when the reply is a JSON array" do
      let(:content) { JSON.generate([ draft ]) }

      it "raises ArgumentError because the root must be an object" do
        expect { described_class.call(agent_name) }.to raise_error(ArgumentError, /object/i)
      end
    end

    context "when the reply is a JSON scalar" do
      let(:content) { "42" }

      it "raises ArgumentError" do
        expect { described_class.call(agent_name) }.to raise_error(ArgumentError, /object/i)
      end
    end
  end

  describe ".call request" do
    before { stub_http_reply }

    it "sends the agent instructions at temperature 0 as free text" do
      described_class.call(agent_name)

      expect(WebMock).to(have_requested(:post, %r{api\.openai\.com}).with { |req|
        body = JSON.parse(req.body)
        body["messages"].any? { |m| m["content"].to_s.include?(instructions) } &&
          body["temperature"] == 0 && !body.key?("response_format")
      })
    end

    it "sends the active prompt version instead of the agent prompt" do
      create(:orchestration_prompt, :active, name: agent_name, system_prompt: "ACTIVE VERSION TEXT", version: 1)

      described_class.call(agent_name)

      expect(WebMock).to(have_requested(:post, %r{api\.openai\.com}).with { |req|
        texts = JSON.parse(req.body)["messages"].map { |m| m["content"].to_s }
        texts.any? { |t| t.include?("ACTIVE VERSION TEXT") } && texts.none? { |t| t.include?(instructions) }
      })
    end
  end
end

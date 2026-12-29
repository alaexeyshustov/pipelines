require "rails_helper"

RSpec.describe Evaluation::PromptImprover do
  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:prompt) { create(:orchestration_prompt, name: agent_name, system_prompt: "You classify emails.", user_prompt: "{{input}}") }
  let!(:experiment) { create(:evaluation_experiment, prompt: prompt, status: :completed) }
  let(:content) { JSON.generate({ system_prompt: "Improved system.", user_prompt: "{{input}}" }) }

  def sent_user_message = asked_chats.sole.messages.find { |message| message.role == :user }.content.to_s

  def make_eval_result(score:, metric_name:, justification:, **attrs)
    dataset_sample = create(:evaluation_dataset_sample, dataset: experiment.dataset)
    sample = create(:evaluation_sample, experiment: experiment, dataset_sample: dataset_sample)
    result = create(:evaluation_evaluation_result, experiment: experiment, sample: sample,
                                                   dataset_sample: dataset_sample, score: score, **attrs)
    create(:evaluation_justification, evaluation_result: result, metric_name: metric_name, justification: justification)
  end

  before do
    create(:evaluation_metric, agent_name: agent_name, name: "accuracy", description: "How accurate is it?")
    stub_replies content
  end

  describe ".call" do
    it "creates a new version of the prompt with the improved texts and enqueues its auto evaluation", :llm do
      stub_replies JSON.generate({ system_prompt: "Better.", user_prompt: "Improved {{input}}" })
      result = nil
      expect { result = described_class.call(experiment: experiment) }
        .to change(Evaluation::Prompt, :count).by(1)
        .and(have_enqueued_job(Evaluation::PromptAutoEvalJob).with { |prompt_id:| expect(prompt_id).to eq(result.id) })

      texts = LlmTestBackend.live? ? { system_prompt: be_present, user_prompt: be_present } : { system_prompt: "Better.", user_prompt: "Improved {{input}}" }
      expect(result).to have_attributes(name: agent_name, version: prompt.version + 1, **texts)
    end

    it "records the improver origin with the source experiment" do
      expect(described_class.call(experiment: experiment).origin).to eq(
        Evaluation::Prompt::Origin.new(kind: "improver", source_prompt_id: nil, source_experiment_id: experiment.id)
      )
    end

    it "keeps the original user_prompt when the LLM returns an empty one" do
      stub_replies JSON.generate({ system_prompt: "Better.", user_prompt: "" })
      expect(described_class.call(experiment: experiment).user_prompt).to eq(prompt.user_prompt)
    end

    it "preserves the output_schema of the current prompt" do
      schema = { "type" => "object", "properties" => { "label" => { "type" => "string" } } }
      prompt.update!(output_schema: schema)
      expect(described_class.call(experiment: experiment).output_schema).to eq(schema)
    end

    it "sends the prompt, metric levels and the derived justification with normalized score to the LLM" do
      Evaluation::Metric.find_by!(name: "accuracy").update!(kind: "score", levels: [ "wrong", "partly right", "right" ])
      make_eval_result(score: 0.6, metric_name: "accuracy", passed: false, confidence: 0.8, justification: "partly right [confidence 0.8]")
      described_class.call(experiment: experiment)

      data = JSON.parse(sent_user_message[/\{.*\}/m])
      expect(data["metrics"].first).to include("kind" => "score", "levels" => [ "wrong", "partly right", "right" ])
      expect(data["scores"].first).to include("score" => 0.6, "passed" => false, "confidence" => 0.8,
                                              "justification" => a_string_including("partly right [confidence 0.8]"))
    end

    it "appends the agent output schema to the user message" do
      create(:orchestration_agent, name: agent_name,
             output_schema: { "type" => "object", "properties" => { "results" => { "type" => "array" } } })
      described_class.call(experiment: experiment)
      expect(sent_user_message).to include("<output_schema>", "\"results\"")
    end

    it "attributes the LLM usage to the experiment", :llm do
      described_class.call(experiment: experiment)
      expect(RubyLLM::ActiveRecord::Usage.where(owner: experiment).count).to be >= 1
    end

    it "falls back to the next model when the primary provider fails" do
      stub_replies RubyLLM::ServerError.new("boom"), content

      expect(described_class.call(experiment: experiment).system_prompt).to eq("Improved system.")
      expect(asked_chats.sole.messages.last.model_id).to eq("mistral-large-latest")
    end

    it "raises ArgumentError when the experiment has no associated prompt" do
      expect { described_class.call(experiment: create(:evaluation_experiment, prompt: nil)) }
        .to raise_error(ArgumentError, /no associated prompt/)
    end

    it "raises Error when the response is not valid JSON" do
      stub_replies "not json"
      expect { described_class.call(experiment: experiment) }
        .to raise_error(Evaluation::PromptImprover::Error, /invalid output/)
    end

    it "raises Error when system_prompt is missing" do
      stub_replies JSON.generate({ user_prompt: "ok" })
      expect { described_class.call(experiment: experiment) }
        .to raise_error(Evaluation::PromptImprover::Error, /Missing system_prompt/)
    end

    it "raises Error when every model fails" do
      stub_replies RubyLLM::UnauthorizedError.new("boom")
      expect { described_class.call(experiment: experiment) }
        .to raise_error(Evaluation::PromptImprover::Error, /LLM call failed/)
    end
  end
end

require "rails_helper"

RSpec.describe Evaluation::UsageScope do
  let(:experiment) { create(:evaluation_experiment) }

  it "returns the block value and restores the previous owner" do
    expect(described_class.call(experiment) { :value }).to eq(:value)
    expect(RubyLLM::Accounting::Usage.owner).to be_nil
  end

  it "owns usage rows of acts_as_chat chats" do
    stub_replies "hi"
    chat = Chat.create!(model: "gpt-5.4")
    described_class.call(experiment) { chat.ask("hello") }

    expect(RubyLLM::ActiveRecord::Usage.where(owner: experiment).pluck(:input_tokens, :output_tokens)).to eq([ [ 1, 1 ] ])
  end

  it "owns usage rows of plain chats", :llm do
    stub_replies "hi"
    chat_options = LlmModels.ref(LlmTestBackend.model_for("gpt-5.4")).chat_options
    described_class.call(experiment) { RubyLLM.chat(**chat_options).ask("hello") }

    expect(RubyLLM::ActiveRecord::Usage.where(owner: experiment).count).to eq(1)
  end

  it "applies inside an ActiveJob run by the test adapter (owner set in #perform)" do
    stub_replies "hi"
    stub_const("UsageScopeProbeJob", Class.new(ApplicationJob) do
      def perform(experiment_id)
        Evaluation::UsageScope.call(Evaluation::Experiment.find(experiment_id)) { Chat.create!(model: "gpt-5.4").ask("hello") }
      end
    end)

    UsageScopeProbeJob.perform_now(experiment.id)

    expect(RubyLLM::ActiveRecord::Usage.where(owner: experiment).count).to eq(1)
  end
end

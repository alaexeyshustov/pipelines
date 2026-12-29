# RubyLLM 2.x refuses to build a provider without credentials, so give every
# provider a placeholder key. Chats are scripted with stub_replies (below), other requests by WebMock/VCR.
# Ollama gets an unroutable base by default (stubbed in specs) and the real one with LLM_TEST_BACKEND=ollama.
RubyLLM.configure do |config|
  config.openai_api_key    = 'test-key' if config.openai_api_key.blank?
  config.mistral_api_key   = 'test-key' if config.mistral_api_key.blank?
  config.gemini_api_key    = 'test-key' if config.gemini_api_key.blank?
  config.ollama_api_base   = LlmTestBackend.api_base
end

require "ruby_llm/test_helper"

# Scripted chat replies: `stub_replies "Done"`, `stub_replies tool_call(:read_rows, table: "emails"), "Done"`.
# They run through the real conversation loop (tools, usage, cost); embeddings and the Judge still need WebMock.
# `:llm` examples answer from the real model when LLM_TEST_BACKEND=ollama, so their script is skipped then,
# as their hosted-provider stubs are.
module ScriptedLlmReplies
  include RubyLLM::TestHelper

  def stub_replies(...)
    return if LlmTestBackend.ollama? && RSpec.current_example.metadata[:llm]

    super
  end
end

RSpec.configure do |config|
  config.include ScriptedLlmReplies
  config.after { RubyLLM::TestHelper::Script.clear }
end

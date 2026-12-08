require "rails_helper"

RSpec.describe Embeddings::Client do
  let(:url) { EmbeddingHelpers::OLLAMA_EMBEDDINGS_URL }

  # module_function leaves private instance copies besides the module-level methods. Mutant mutates those
  # (Embeddings::Client#documents, #query), so the specs exercise them through a host that includes the module.
  let(:host) { stub_const('EmbeddingClientHost', Class.new { include Embeddings::Client }).new }

  def vector(seed) = Array.new(described_class::DIMENSIONS) { |i| (seed + i) / 10_000.0 }

  def stub_ollama(*vectors)
    body = { data: vectors.map { |v| { embedding: v } }, usage: { prompt_tokens: 3 } }.to_json
    stub_request(:post, url).to_return(status: 200, body:, headers: { "Content-Type" => "application/json" })
  end

  describe "module-level calls" do
    it "embed documents and queries like the instance copies" do
      stub_ollama(vector(1))
      expect(described_class.documents([ "a" ])).to eq([ vector(1) ])
      expect(described_class.query("b")).to eq(vector(1))
    end
  end

  describe ".documents" do
    it "uses the given model instead of the configured one" do
      stub_ollama(vector(1))
      host.send(:documents, [ "x" ], model: "custom-embedder")
      expect(a_request(:post, url).with(body: hash_including("model" => "custom-embedder"))).to have_been_made
    end

    it "defaults to the configured embedding model" do
      stub_ollama(vector(1))
      host.send(:documents, [ "x" ])
      expect(a_request(:post, url).with(body: hash_including("model" => LlmModels.embedding))).to have_been_made
    end

    it "returns one vector per text from a single request" do
      stub_ollama(vector(1), vector(2))
      expect(host.send(:documents, [ "first", "second" ])).to eq([ vector(1), vector(2) ])
      expect(a_request(:post, url)).to have_been_made.once
    end

    it "asks the configured model for 1024 dimensions without any instruction" do
      stub_ollama(vector(1))
      host.send(:documents, [ "plain text" ])
      expect(a_request(:post, url).with(body: hash_including(
        "model" => "qwen3-embedding:0.6b", "dimensions" => 1024, "input" => [ "plain text" ]
      ))).to have_been_made
    end

    it "makes no request for no texts" do
      expect(host.send(:documents, [])).to eq([])
      expect(a_request(:post, url)).not_to have_been_made
    end
  end

  describe ".query" do
    it "passes the given model through" do
      stub_ollama(vector(1))
      host.send(:query, "q", model: "custom-embedder")
      expect(a_request(:post, url).with(body: hash_including("model" => "custom-embedder"))).to have_been_made
    end

    it "defaults to the configured embedding model" do
      stub_ollama(vector(1))
      host.send(:query, "q")
      expect(a_request(:post, url).with(body: hash_including("model" => LlmModels.embedding))).to have_been_made
    end

    it "sends exactly one input" do
      stub_ollama(vector(1))
      host.send(:query, "q")
      expect(a_request(:post, url).with { |req| JSON.parse(req.body)["input"].size == 1 }).to have_been_made
    end

    it "prefixes the Qwen3 retrieval instruction and returns a single vector" do
      stub_ollama(vector(5))
      expect(host.send(:query, "lease terms")).to eq(vector(5))
      expected = "Instruct: Given a search query, retrieve relevant emails and documents\nQuery: lease terms"
      expect(a_request(:post, url).with(body: hash_including("input" => [ expected ]))).to have_been_made
    end
  end
end

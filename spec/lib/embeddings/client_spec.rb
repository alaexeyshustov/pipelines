require "rails_helper"

RSpec.describe Embeddings::Client do
  let(:url) { EmbeddingHelpers::OLLAMA_EMBEDDINGS_URL }
  let(:mistral_url) { "https://api.mistral.ai/v1/embeddings" }

  # module_function leaves private instance copies besides the module-level methods. Mutant mutates those
  # (Embeddings::Client#documents, #query), so the specs exercise them through a host that includes the module.
  let(:host) { stub_const('EmbeddingClientHost', Class.new { include Embeddings::Client }).new }

  def vector(seed, size = described_class::DIMENSIONS) = Array.new(size) { |i| (seed + i) / 10_000.0 }

  def embeddings_response(*vectors)
    { status: 200, headers: { "Content-Type" => "application/json" },
      body: { data: vectors.map { |v| { embedding: v } }, usage: { prompt_tokens: 3 } }.to_json }
  end

  def stub_ollama(*vectors) = stub_request(:post, url).to_return(embeddings_response(*vectors))

  def stub_mistral(*vectors) = stub_request(:post, mistral_url).to_return(embeddings_response(*vectors))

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
      host.send(:documents, [ "x" ], model: LlmModels.ref("ollama/custom-embedder"))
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

    it "asks a local model other than Qwen3 for its native size" do
      stub_ollama(vector(1))
      host.send(:documents, [ "x" ], model: LlmModels.ref("ollama/bge-m3"))
      expect(a_request(:post, url).with { |req| !JSON.parse(req.body).key?("dimensions") }).to have_been_made
    end

    it "embeds through Mistral for mistral-embed, with no size asked and no Ollama call" do
      stub_mistral(vector(1))
      expect(host.send(:documents, [ "plain text" ], model: LlmModels.ref("mistral-embed"))).to eq([ vector(1) ])
      expect(a_request(:post, mistral_url).with { |req|
        JSON.parse(req.body) == { "model" => "mistral-embed", "input" => [ "plain text" ] }
      }).to have_been_made
      expect(a_request(:post, url)).not_to have_been_made
    end

    it "embeds through Mistral when the configured model is mistral-embed" do
      Setting.create!(key: "embedding_model", value: "mistral-embed")
      stub_mistral(vector(1))
      expect(host.send(:documents, [ "x" ])).to eq([ vector(1) ])
      expect(a_request(:post, url)).not_to have_been_made
    end

    it "raises a clear error when the model's vectors do not have 1024 dimensions" do
      stub_ollama(vector(1), vector(2, 768))
      expect { host.send(:documents, [ "a", "b" ], model: LlmModels.ref("ollama/nomic-embed-text")) }
        .to raise_error(described_class::DimensionMismatch,
                        "nomic-embed-text returns 768-dimensional vectors; embeddings must have 1024 " \
                        "(Embeddings::Client::DIMENSIONS)")
    end

    it "makes no request for no texts" do
      expect(host.send(:documents, [])).to eq([])
      expect(a_request(:post, url)).not_to have_been_made
    end
  end

  describe ".query" do
    it "passes the given model through" do
      stub_ollama(vector(1))
      host.send(:query, "q", model: LlmModels.ref("ollama/custom-embedder"))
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

    it "sends the query as is to a model other than Qwen3" do
      stub_mistral(vector(5))
      expect(host.send(:query, "lease terms", model: LlmModels.ref("mistral-embed"))).to eq(vector(5))
      expect(a_request(:post, mistral_url).with(body: hash_including("input" => [ "lease terms" ]))).to have_been_made
    end
  end
end

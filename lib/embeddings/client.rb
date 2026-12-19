module Embeddings
  # Turns text into vectors with the configured embedding model (LlmModels.embedding_ref; ADR 0014): local Ollama
  # Qwen3 in development and test, hosted mistral-embed in production (GH #257). Every model must produce vectors of
  # DIMENSIONS, the size Embedding stores (has_neighbors :vector).
  module Client
    DIMENSIONS = 1024
    QUERY_INSTRUCTION = "Given a search query, retrieve relevant emails and documents".freeze
    # Qwen3 embeddings can be cut to any size up to their native one, so DIMENSIONS is asked for, and they need a task
    # instruction on the query side only, which RubyLLM does not add. Other models return their native size and embed
    # a query as is (mistral-embed has a fixed size; Mistral documents no output_dimension for it).
    QWEN3 = /qwen3-embedding/i

    # The configured model's vectors do not fit Embedding's vector column.
    class DimensionMismatch < StandardError; end

    module_function

    # One vector per text, from a single request.
    def documents(texts, model: LlmModels.embedding_ref)
      return [] if texts.empty?

      dimensions = DIMENSIONS if qwen3?(model)
      vectors = RubyLLM.embed(texts, model: model.model, provider: model.provider, assume_model_exists: model.local?,
                                     dimensions:).vectors
      check_dimensions(vectors, model)
    end

    def query(text, model: LlmModels.embedding_ref)
      text = "Instruct: #{QUERY_INSTRUCTION}\nQuery: #{text}" if qwen3?(model)
      documents([ text ], model:).first
    end

    def qwen3?(model) = QWEN3.match?(model.model)

    def check_dimensions(vectors, model)
      wrong = vectors.find { |vector| vector.size != DIMENSIONS }
      return vectors unless wrong

      raise DimensionMismatch, "#{model.model} returns #{wrong.size}-dimensional vectors; embeddings must have " \
                               "#{DIMENSIONS} (Embeddings::Client::DIMENSIONS)"
    end
  end
end

# Local models (Ollama)

Run Ollama (`OLLAMA_API_BASE`, default `http://localhost:11434/v1`; `OLLAMA_API_KEY` optional behind auth proxy). Dev/test embeddings default to `ollama/qwen3-embedding:0.6b` ([ADR 0014](adr/0014-embedding-model.md)); chat models stay hosted unless set to `ollama/<model>`.

## Timeouts (`config/initializers/ruby_llm.rb`)
- `RUBYLLM_CONNECT_TIMEOUT` (10 s): a stopped Ollama box fails fast with `RubyLLM::ConnectionError` (`timeout?` true) instead of holding the request timeout.
- `RUBYLLM_REQUEST_TIMEOUT` (300 s): raise it for large local models whose first token is slow on a cold load.
- `RUBYLLM_MAX_RUN_TIME` (default request timeout × 4 attempts + 60): a persisted chat run without progress this long is treated as crashed and resumed; keep it above every retry of one request and the slowest tool call.
- A timeout is retried on the same model (`max_retries`, 3), then a fallback or the job's transport retry takes over; pipeline action runs record it as `transport_error`.

## Model ids (`LlmModels.ref` -> `LlmModels::ModelRef`)
- Only local provider slugs (`ollama`, `gpustack`) act as a `provider/model` prefix (split on first `/`, preserving tags/paths like `ollama/hf.co/org/model`). Hosted OpenRouter ids (`anthropic/claude-haiku-4.5`) stay bare and resolve via the registry.
- Helpers (`declare_on`, `apply_to`, `chat_options`, `fallback`) pass `provider:` and `assume_model_exists: true` so local models work without syncing. Syncing records `/api/show` capabilities and offers `ollama/<model>` in pickers.
- Agents need tool calling (`tools` -> `function_calling`) and structured output (recommended: Qwen3 8B+, Llama 3.1+).

## Evaluation caveats
- **Judge:** `Evaluation::Judge::ModelChoice` requires the `judgment` capability (e.g. a synced Ollama decision model such as `clef-flash` used in `e2e/`); otherwise it falls back to `LlmModels.judge` then hosted `jev-latest`.
- **Fallbacks:** `LlmModels.evaluation_fallbacks` defaults to none when `EVALUATION_LLM_MODEL` is local (explicit `EVALUATION_FALLBACK_MODELS`/Setting still overrides).
- **Cost:** Ollama has no pricing; `ExperimentUsageQuery` and monitoring record `$0`.

## Live tests (`LLM_TEST_BACKEND=ollama`)
`LLM_TEST_BACKEND=ollama bundle exec rspec` runs `:llm`-tagged specs against local Ollama (`OLLAMA_TEST_MODEL`, default `qwen3`; `spec/support/llm_test_backend.rb`).
- Routes `LlmModels.*` to `ollama/$OLLAMA_TEST_MODEL`, clears `EVALUATION_FALLBACK_MODELS`, bypasses VCR/WebMock for Ollama while raising on hosted LLM requests (Gmail/GitHub cassettes still replay), and skips `stub_replies` scripts in `:llm` examples.
- Unreachable Ollama, unpulled model, or unsupported structured output (e.g. `501` on MLX) skips examples; assertions check output shape only (`LlmTestBackend.live?`). Default `bundle exec rspec` stays offline.

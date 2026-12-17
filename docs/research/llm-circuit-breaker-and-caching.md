# Research: LLM circuit breaker and response caching (GH #319, features 2 and 3)

Question: how should pipelines skip a failing provider for a cooldown (feature 2), and cache LLM responses by input hash (feature 3), without adopting `ruby_llm-agents`?
Sources: this repo at `3f2637fe`; `ruby_llm` 2.2.3 as installed (`lib/ruby_llm/...`, identical to [tag v2.2.3](https://github.com/crmne/ruby_llm/tree/v2.2.3) for `chat.rb`, `fallback.rb` and `transport/connection.rb`, diffed); [ruby_llm-agents v3.16.0 @ `bec005a`](https://github.com/adham90/ruby_llm-agents/tree/bec005a4783316033d4c275df582e4c6efcc318c) (below `agents:` = `lib/ruby_llm/agents/` at that SHA); [stoplight v6.0.1 @ `fdd803b`](https://github.com/bolshakov/stoplight/tree/fdd803b53bb2ce5fbe0b402059536202598f4fe1); [circuitbox v2.0.0 @ `a85df31`](https://github.com/yammer/circuitbox/tree/a85df31f89d784f10ded46a1bf272fbd12907841); railties/activesupport 8.1.4.1 as installed; the rubygems.org API. Checked on 2026-12-17.

**Short answer.**
1. **Breaker: hand-roll it (about 60 lines plus a one-row-per-provider table), keyed by provider.** Hook it at RubyLLM's `request.ruby_llm` boundary. Every provider HTTP call goes through it: chat, judge, OCR and embeddings. When the circuit is open it raises a `RubyLLM::ServiceUnavailableError` subclass, so a RubyLLM fallback chain moves straight to the next model. The main benefit is avoiding hung calls: today one hung call can take up to 4 × 300 s. Effort **M**.
2. **Cache: don't build it yet.** No production step is deterministic (no temperature set), and the app already avoids repeat calls: OCR is content-addressed, classification skips classified records, and a resumed run keeps completed steps. Evals already replay from VCR for free. First add a **shadow digest** (S) to measure repeat requests. Build the table-backed cache (M) only if the repeat rate justifies it.
3. **Don't add a cloud→Ollama fallback first.** The production classifier is `RubyLLM::Judge`, which has no fallbacks, and no local model can judge yet.

---

## 1. Repo facts (Step 0)

| # | Assumption | Verdict | Evidence |
|---|---|---|---|
| 1 | `ruby_llm` 2.2.3 and `ruby_llm-monitoring` 0.4.0; `ruby_llm_usages` table; `ExperimentUsageQuery` reads it | **Confirmed** | `Gemfile:12,14`; `Gemfile.lock:576,587`; `db/structure.sql:222`; migrations `db/migrate/20261027082116_prepare_ruby_llm_v2_upgrade.rb` … `20261116112431_upgrade_ruby_llm_to_2_2.rb`; `app/services/evaluation/experiment_usage_query.rb:37-39` |
| 2a | No circuit breaker | **Confirmed** | No `circuit`/breaker match in `app lib config evals` |
| 2b | No fallback in app/lib | **Corrected.** RubyLLM fallbacks exist, but only for the evaluation helper chats, and they are **cloud→cloud**: `Evaluation::AuxiliaryAgent` falls back to `mistral-large-latest` by default. `PromptImprover` logs `after_fallback`. | `lib/evaluation/auxiliary_agent.rb:6-9`; `config/initializers/llm_models.rb:65-72`; `lib/evaluation/prompt_improver.rb:91-96` |
| 2c | Local qwen is the "fallback classifier" | **Corrected.** A local model is picked **by config only**: a model setting written as `ollama/<model>` is parsed into a `ModelRef` with `provider: :ollama`. No code switches from cloud to local at runtime. | `config/initializers/llm_models.rb:15-33`; `docs/local_models.md:9,13` |
| 2d | How pipeline agents pick a model; error handling | `ActionExecutor#run_as_agent` builds the agent with `RuntimeAgentBuilder`. The model is the pipeline's model, or else the agent record's model, with no fallbacks and no app retry. Errors are mapped to `provider_http_error`/`transport_error` by `NormalizeActionRunFailure`. `ProviderErrorResponse` only parses the error body for the message; it does not retry. | `lib/orchestration/action_executor.rb:52-58,97-101`; `lib/orchestration/agent_resolution_policy.rb:27-29`; `lib/orchestration/runtime_agent_builder.rb:24-27`; `lib/orchestration/normalize_action_run_failure.rb:13-29`; `lib/orchestration/provider_error_response.rb:36-45` |
| 2e | The classifier | Email/document classification is `Tags::Classifier` → `RubyLLM::Judge` with `LlmModels.judge` (default `gpt-6-luna`). It is not a chat agent. In RubyLLM, fallbacks exist only on `Chat`/`Agent`; `judge.rb`, `ocr.rb` and `embedding.rb` have none. | `app/services/tags/classifier.rb:83-91`; `config/initializers/llm_models.rb:74`; `chat.rb:950`, `agent.rb:510` |
| 3 | Mistral OCR client; no fallback; #398 retries | **Confirmed, with detail.** OCR goes **through RubyLLM** (`RubyLLM.ocr(..., provider: :mistral)`). Provider and transport errors come back as `Result#error`. A transient failure is recorded with `permanent: false`; after `MAX_ATTEMPTS = 3` the file is "settled" and skipped until its row is deleted. OCR is called only for bytes not already stored as a Document (checksum). | `app/services/document/text_extractor.rb:15,47-48,64-71`; `app/models/document/extraction_failure.rb:8,13-15`; `app/services/document/ingest_email_attachments.rb:65-67,81-84`; `app/jobs/document/sync_drive_job.rb:77,85-87,95-96` |
| 4 | Solid Queue; cache stores | **Confirmed** for Solid Queue (`config/application.rb:49-50`), memory store in development (`config/environments/development.rb:29`) and null store in test (`config/environments/test.rb:23`). **Production: no store set** (`production.rb:46-47` is commented out), so Rails falls back to `[:file_store, "tmp/cache/"]` (railties 8.1.4.1 `lib/rails/application/configuration.rb:58`). Neither Solid Cache nor Redis is in the Gemfile (only `solid_queue`, `Gemfile:44`). The `web` and `jobs` containers share only the `storage` volume (`compose.yaml:3-13,25-27`), so `tmp/cache` is **per container and not shared**. Jobs run as 1 process × 10 fibers (`config/queue.yml:7-11`). Both SQLite DBs live on the shared volume (`compose.yaml:12-13`). | |
| 5 | A single choke point | **No app-level one.** There are 11 call sites: `action_executor.rb:55`, `tags/classifier.rb:84`, `text_extractor.rb:68`, `lib/embeddings/client.rb:14`, `interviews/email_extractor.rb:65-68`, `evaluation/sampler.rb:39-42`, `prompt_improver.rb:79`, `metric_extractor.rb:14`, `metric_suggester.rb:39`, `synthetic_dataset_job.rb:70-73` and `tools/emails/classify_tool.rb:39`. **Inside RubyLLM there is one:** every provider HTTP call goes through `Transport::Connection#post/get`, which wraps it in `request.ruby_llm` with `provider:` in the payload (`transport/connection.rb:151-170,192-207`). OCR, judge and embed all post there (`protocol.rb:510,533,326`). | |
| 6 | Evals and VCR | `evals/` runs the real steps. Cassettes are `record: :once` and match on method, URI and body (`evals/support/vcr.rb:13`). Keyless replay is free (`evals/README.md:63,65`). Evals run under RSpec, so the test env's `null_store` is in effect. `Evaluation::` experiments sample through `SamplingGateway` → `RuntimeAgentBuilder` (`sampler.rb:47-53`), persist one `Sample` per dataset sample (`sampler.rb:56-64`) and attribute usage with `UsageScope` (`app/jobs/evaluation/sample_job.rb:48`). | |
| 7 | Deterministic steps | **Corrected: none in production.** `orchestration_agents` has no temperature column (`db/structure.sql:92`). `EmailsClassifier`/`RecordsNormalizer` set none (`lib/orchestration/agents/*.rb`). Only `Evaluation::MetricSuggestionAgent` uses `temperature 0` (`lib/evaluation/metric_suggestion_agent.rb:6`); `SyntheticDatasetJob` uses 0.7 (`:71`). Side-effecting tools: `Records::UpdateRowsTool` (`records_normalizer.rb:5`) and the Gmail label tools in `app/tools/emails/`. Judge, OCR and embed take no tools. | |

Two more facts matter for both features. A resumed run keeps completed ActionRuns (`lib/orchestration/step_action_runs.rb:2-4`). Classification touches only pending or failed records (`lib/orchestration/executors/classify_records.rb:3-5,21`; `app/services/tags/classify.rb:3-5`).

## 2. Circuit breaker

**How ruby_llm-agents does it.**
- **Scope.** One breaker per agent class × model, not per provider (`agents:infrastructure/circuit_breaker.rb:195-212`; `agents:pipeline/middleware/reliability.rb:317-326`).
- **Defaults.** 10 errors within 60 s open it for 300 s (`circuit_breaker.rb:42`).
- **Storage.** State lives in `Rails.cache` unless configured otherwise (`agents:core/configuration.rb:862-864`). "Open" is a key with a cooldown TTL (`circuit_breaker.rb:74-76,177-178`).
- **Window.** The docs call it "rolling", but it is a fixed window that starts at the first failure: the counter is written once with a TTL, then incremented (`circuit_breaker.rb:10`; `cache_helper.rb:83-88`).
- **Reset.** A success deletes the counter (`:103-105`). There is no half-open state: when the TTL expires, all traffic resumes.
- **How a call uses it.** The middleware skips a model whose breaker is open (`reliability.rb:104-111`) and raises `CircuitBreakerOpenError` only when every model was skipped (`:151-160`). It records a failure for every exception, including the programming errors it re-raises at once, because `record_failure!` runs before the non-fallback check (`:216-222`).

**What RubyLLM 2.2.3 already covers.**
- **Retries.** Faraday retries 3 times with backoff on 429/5xx/529 and connection errors (`configuration.rb:300-328`; `transport/connection.rb:269-284,350-363`).
- **Timeout.** `request_timeout` defaults to 300 s (`configuration.rb:273`), and the app leaves it alone (`config/initializers/ruby_llm.rb`). A hung provider can therefore cost about 4 × 300 s per call per fiber.
- **Chat fallbacks.** `with_fallbacks` / `fallbacks` default to `on: Fallback::DEFAULT_ERRORS`: RateLimit, Server, ServiceUnavailable, Overloaded and Connection (`fallback.rb:28-34`).
- **Retry vs fallback.** When a fallback is queued, a connection error or a retry hint over 2 s goes to the fallback instead of a retry (`connection.rb:26,297-305`).
- **Stand-in.** Within one `complete` run, a fallback that took over keeps answering (`chat.rb:2166-2187`). This is a per-chat, per-run mini-breaker that is not shared between chats.
- **Callbacks.** `before_fallback`/`after_fallback` (`chat.rb:1502,1508`) can only observe; they cannot skip a model.
- **No breaker** in RubyLLM.

**Gem vs hand-rolled.** Hand-rolled. Neither gem fits:
- **stoplight 6.0.1** (released 2026-11-07) has about 6,150 lines and supports only in-memory, Redis or Valkey stores (`data_store.rb:7,42`; `README.md:380-384`). Neither store is shared across the two containers without Redis.
- **circuitbox 2.0.0** has about 800 lines and no runtime dependencies, but its last release was 2023-05-04. Its default store is per process. A shared store needs Moneta with increment, expiry and bulk read (`README.md:115-128`; `circuit_breaker.rb:11-15,193,243`), which adds a dependency for one row of state.

**Proposed design.**
- **Hook.** One subscriber registered with `RubyLLM::Support::Instrumentation.subscribe`. It wraps `request.ruby_llm` and can short-circuit before the HTTP call (`support/instrumentation.rb:13-36`; the call site is `connection.rb:199`). RubyLLM's own OpenTelemetry and evaluation runner use the same protocol (`open_telemetry.rb:24,43`; `evaluation/runner.rb:20`). The API is `# :nodoc:`, so pin it with a spec that fails if the wrapping changes. A plain `ActiveSupport::Notifications` subscriber can count failures (`payload[:exception_object]`, activesupport `notifications/instrumenter.rb:60-61`) but cannot skip a call. Use that as the fallback design if the nodoc API changes, with guards at the 4 production call sites.
- **Key.** The provider slug, which is `payload[:provider]` (`connection.rb:194`). Outages are per provider. Mistral OCR and the default `emails_agent` (`mistral-large-latest`) share one circuit, which is what we want.
- **What counts as a failure.** `Fallback::DEFAULT_ERRORS`, raised after RubyLLM's own retries, since one event covers the whole retried request. Not 4xx, schema or programming errors.
- **Open error.** `Llm::CircuitOpenError < RubyLLM::ServiceUnavailableError`. In a fallback chain it moves straight to the next model (`chat.rb:2153-2158,2201-2209`). It is not in `ApplicationJob::TRANSPORT_ERRORS` (`app/jobs/application_job.rb:3`), so `retry_on` does not spin on it.
- **State.** One table row per provider in the primary SQLite DB, which is on the shared volume: `llm_circuits(provider PK, failures, window_started_at, opened_until, last_error)`. Updates are single atomic `UPDATE`s. If the store fails (an `ActiveRecord` error), **fail open**: allow the call and log it. If SQLite is down, the app is down anyway. `Rails.cache` is not an option: it is per container in production and a `null_store` in test.
- **Defaults.** 5 failures in 2 min open the circuit for 5 min. After the cooldown, one failure re-opens it at once (half-open).
- **Events.** Emit `circuit_open.pipelines`, not a `*.ruby_llm` name, because ruby_llm-monitoring stores every `/ruby_llm/` event (`ruby_llm-monitoring 0.4.0 engine.rb:53`).

**Interaction with existing handling.**
- **Pipeline step.** `NormalizeActionRunFailure` falls through to the bare message (`:18`). Add a `circuit_open` category with `retry_at`. The run fails fast and is resumed later; resume keeps completed steps.
- **Classification.** `Tags::Classify` marks the record failed (a `RubyLLM::Error`). `SyncDriveJob` requeues failed documents after `REQUEUE_AFTER = 1.hour` (`app/jobs/document/tag_job.rb:14`), so a later retry already exists.
- **Mistral OCR (no fallback): fail fast and defer, without counting an attempt.** Today every failing file in an outage gets `attempts += 1`, so three syncs during one outage settle every new file for good. `CircuitOpenError` should be treated as "not attempted": in `IngestEmailAttachments#ingest_one`/`failed` and `SyncDriveJob#sync`/`failed` (`ingest_email_attachments.rb:42-67`; `sync_drive_job.rb:72-87`), skip `record!` and count it as `deferred`. The next scheduled sync retries it. No new job is needed.

```ruby
# lib/llm/circuit_breaker.rb (sketch)
module Llm
  class CircuitOpenError < RubyLLM::ServiceUnavailableError
    attr_reader :retry_at
    def initialize(provider, retry_at) = (@retry_at = retry_at; super("#{provider} circuit open until #{retry_at.iso8601}", provider:))
  end

  class CircuitBreaker # RubyLLM::Support::Instrumentation subscriber
    TRIPS = RubyLLM::Fallback::DEFAULT_ERRORS

    def instrument(name, payload)
      return yield unless name == "request.ruby_llm"
      provider = payload[:provider].to_s
      if (until_at = Circuit.open_until(provider)) # rescues AR errors -> nil (fail open)
        raise CircuitOpenError.new(provider, until_at)
      end
      yield.tap { Circuit.success!(provider) }   # writes only when failures > 0
    rescue *TRIPS => e
      Circuit.failure!(provider, e) unless e.is_a?(CircuitOpenError)
      raise
    end
  end
end
# config/initializers/llm_circuit_breaker.rb
RubyLLM::Support::Instrumentation.subscribe(Llm::CircuitBreaker.new) unless Rails.env.test?
```

**Add a cloud→Ollama fallback first?** No. The breaker pays off on its own, by failing fast instead of hanging for up to 20 minutes. And the classifier and OCR cannot fall back at all: `Judge` has no fallbacks, and `docs/local_models.md:26` says there is no local judgment model yet. A local fallback would help only the chat agents (`ActionExecutor`, through `RuntimeAgentBuilder` + `LlmModels.ref(...).fallback`, `llm_models.rb:56`). Add it as a separate small change after the breaker; the breaker then skips the dead cloud provider in that chain.

**Open questions / risks.**
- Count `PaymentRequiredError`/`UnauthorizedError` (402/401, e.g. Mistral OCR without a paid plan, `evals/README.md:62`)? They are permanent until a human acts, so a longer cooldown is reasonable, but they are not in `DEFAULT_ERRORS`.
- Per provider may be too coarse for 429s from one model. Watch this in the feature-1 cost data.
- The subscriber is global, so specs need it off (as in the sketch) or injected.
- An open Ollama circuit fails `Document::EmbedJob` without a retry (it only retries `ConnectionError`, `embed_job.rb:8`). Add `retry_on Llm::CircuitOpenError, wait: ->(e) { e.retry_at - Time.current }`.

**Effort: M** (migration, subscriber, error class, OCR deferral, failure category, specs, RBS).

## 3. Response caching

**How ruby_llm-agents does it.**
- **Placement.** A `Cache` middleware runs before `Reliability`, so a hit skips the breaker and retries (`agents:pipeline/builder.rb:139-146`).
- **Key.** `agent_type / agent class / model / tenant / sha256(input) / sha256(options)` (`middleware/cache.rb:195-207,233-235`). The options are `system_prompt assistant_prefill temperature schema messages thinking attachments` plus tool **names** (`:176-178,217-227`). There is no version or prompt-template hash: instructions count only as the rendered `system_prompt`.
- **`key:` option.** The `cache ... key:` DSL (`dsl/caching.rb:62-78`) is not used by the middleware. Only `BaseAgent#cache_key_data` reads the excludes (`base_agent.rb:499-510`), and nothing calls `agent_cache_key` at this SHA (grep).
- **Write.** Only on success (`cache.rb:60-64`).
- **Store and TTL.** `Rails.cache` with a default TTL of 1 h (`dsl/caching.rb:28`; `cache.rb:272-279`). Read and write errors are swallowed (`:261-279`).
- **Recording hits.** A hit is recorded as an execution with `cache_hit: true` and 0 tokens/cost (`middleware/instrumentation.rb:419`; `core/instrumentation.rb:844-868`). Budgets ignore hits (`middleware/budget.rb:46`).

**What RubyLLM covers.** No response cache. `with_caching`/`CachedContent` is provider-side **prompt** caching (`cached_content.rb:4-8`).

**Which pipelines steps are safe to cache.** None are deterministic (§1 row 7), so a cache would *pin the first answer*.

| Step | Safe? | Saves in practice |
|---|---|---|
| `Tags::Classifier#judge` (no tools; input = item JSON + questions) | Yes, if pinned answers are acceptable | Little: classified records are skipped. Savings come from a failed record whose first judge call succeeded, and from future forced re-tags, since the threshold is applied after the judge (`classifier.rb:44-51`). |
| Pipeline agent without tools (`ActionExecutor`) | Yes, with `policy.tools` empty | Little: resume keeps completed steps |
| Agents with tools (RecordsNormalizer, Gmail labels) | **No**: the side effect is the point, and read tools depend on DB state | — |
| OCR | Yes, but redundant: already content-addressed by Document checksum | ~0 |
| Embeddings | Redundant: local Ollama at $0, and unchanged text is already skipped by digest (`app/services/embeddings/embed.rb:1-3`) | 0 |
| Eval experiments (`Sampler`) | Only as an explicit opt-in: reruns exist to measure variance | Depends on use |
| `evals/` cases | **No**: VCR already replays for free, and the test env is a null store | 0 |

**Proposed design (if the shadow digest justifies it).**
- **Hook.** Wrap the two call sites, `Tags::Classifier#judge` and `ActionExecutor#run_as_agent` (tool-less only), in `Llm::ResponseCache.fetch(scope:, parts:) { ... }`. Cache the parsed domain output: judge answers as `{name => {probability:|choice:}}`, and the agent's `{output, raw_content}`. Don't cache RubyLLM messages; rebuilding a `Chat` from a cache is invasive.
- **Key.** `sha256(JSON.generate(canonical))` over:
  - `KEY_VERSION` and `scope` (`"tags.judge"`, `"agent:<name>"`);
  - the resolved model and provider (`ModelRef`);
  - a sha256 of the **full instructions** (`UNTRUSTED_INPUT_PREAMBLE` + prompt, `runtime_agent_builder.rb:39-42`) or of the questions hash;
  - the output schema and tool names (must be `[]`);
  - temperature and params;
  - the input JSON with sorted keys;
  - the `RubyLLM::VERSION` major version.

  Hashing prompt *content* invalidates on any prompt edit (DB-stored prompts, overrides) with no version to bump. Don't include: owner, metadata, chat id.
- **Store.** A table `llm_response_cache_entries(key unique, scope, model, provider, response json, cost decimal, hits int, last_hit_at, expires_at)` in the primary DB. `Rails.cache` is per container and wiped on rebuild (`Dockerfile:58`). A table is shared, durable and inspectable, and can be purged by scope or model. TTL is 30 days, pruned by a `config/recurring.yml` entry.
- **Cost data.** A hit makes no provider call, so RubyLLM writes **no** `ruby_llm_usages` row. Keep it that way: don't fake zero-cost rows in RubyLLM's table, where `status`/`operation` CHECKs and `cache_read_tokens` mean something else (`db/structure.sql:222`). Store the miss's `cost` on the entry. Savings = Σ `hits × cost`. Flag the hit on the step: `agent_snapshot["cache_hit"] = true` (`action_executor.rb:60-70`).
- **Shadow mode first (S).** In the breaker's subscriber or a `before_request` callback (`chat.rb:1518`), log `sha256(payload)` per `request.ruby_llm`/chat call. Count duplicates over a week of real runs. That count, with the feature-1 cost data, is the go/no-go signal.

```ruby
module Llm
  module ResponseCache
    def self.fetch(scope:, parts:, ttl: 30.days)
      return yield unless Rails.configuration.x.llm_response_cache # off in test/evals
      key = Digest::SHA256.hexdigest(JSON.generate([KEY_VERSION, scope, parts.deep_sort]))
      if (hit = Entry.live.find_by(key:)) then hit.increment!(:hits); return hit.response end
      yield.tap { |response| Entry.upsert({ key:, scope:, response:, expires_at: ttl.from_now }, unique_by: :key) }
    rescue ActiveRecord::ActiveRecordError then yield # store down: call the model
    end
  end
end
```

**Open questions / risks.**
- Pinning hides model drift and variance, so it must be opted into per scope.
- A cached judge answer outlives a tag-set change only if the questions are in the key, which they are.
- A non-deterministic first answer becomes permanent for the TTL.
- The cache must stay off in eval and test runs, or it masks cassette mismatches.

**Effort:** shadow digest **S**; full cache **M**.

## 4. Recommended order and rejected options

1. **Feature 1 (cost/usage per step)** first, as #319 says. The breaker's value and the cache go/no-go both read from it.
2. **Breaker (M)**: it removes the worst case, a hung provider costing about 20 min per call per fiber, and stops outages from settling OCR files.
3. **Shadow digest (S)**: measure repeat requests before building a cache.
4. **Cloud→Ollama fallback for chat agents (S)**: optional, after the breaker.
5. **Response cache (M)**: only if step 3 shows meaningful repeats.

Rejected:
- `ruby_llm-agents`: its own execution table and base class would run beside Run/Step (#319 constraint).
- stoplight: about 6.1k lines and Redis/Valkey for shared state; no Redis here.
- circuitbox: needs Moneta for a shared store; last release 2023.
- `Rails.cache` for breaker or cache state: a per-container file store in production and a null store in test.
- A breaker per agent × model (the gem's choice): outages are per provider, and Judge/OCR have no model chain.
- Breaker via a plain AS::Notifications subscriber only: it can count failures but cannot skip a call.
- Faking zero-cost `ruby_llm_usages` rows for cache hits: they would pollute RubyLLM's table; track hits on the cache entry instead.
- Caching OCR, embeddings or `evals/` runs: already content-addressed, $0, or replayed by VCR.

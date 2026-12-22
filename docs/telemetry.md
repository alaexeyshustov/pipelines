# Telemetry (OpenTelemetry)

Traces of requests and pipeline runs. Decisions and the reasons for them: [ADR 0022](adr/0022-opentelemetry-telemetry.md). GH #269; the backend, Kamal setup and dashboard auth come with step 5 (after #213).

## Setup

`config/initializers/opentelemetry.rb` configures the SDK in every environment. Spans are exported over OTLP (HTTP/protobuf) only when both hold:

- the env is not `test`;
- `OTEL_EXPORTER_OTLP_ENDPOINT` is set (for a local collector: `http://localhost:4318`).

| Variable | Effect |
|---|---|
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Turns export on (not in `test`). |
| `OTEL_SERVICE_NAME` | Service name, default `pipelines`. |
| `OTEL_TRACES_EXPORTER` | Ignored: the initializer pins it to `none` and adds the exporter itself. |

Without an endpoint, spans are created and dropped. In specs, `spec/support/opentelemetry.rb` attaches an in-memory exporter (`otel_spans`, `otel_span_named`, `otel_ancestors`).

## What is traced

- Requests (Rack and ActionPack), jobs (Active Job; the span is named after the job class), outbound HTTP (Faraday), LLM calls (`RubyLLM::OpenTelemetry`, `content: false`).
- One `sql` span per statement (`Telemetry::SqlSpans`), only inside a trace.
- `Async::Helpers.with_semaphore` and `with_barrier` pass the context into their children, so parallel actions stay in the run's trace.

## Never recorded

- SQL text, bound values, job arguments, request or response bodies, prompts and model output.
- Exception messages: a span event `exception` has only `exception.type` and the stack frames (`exception.stacktrace`), never the message (`Telemetry::SpanRedaction`).
- Query strings: `url.query` becomes `[FILTERED]`, and `http.target`, `http.url`, `url.full` lose theirs (`Telemetry::SpanRedaction`).

Specs in `spec/telemetry/` guard each of these. Adding an instrumentation means checking what it records first.

## Rails Pulse findings

Trialled on a scratch copy during the issue; the tool was not adopted.

- Pre-1.0, MIT, effectively one maintainer; minor releases change schema and need a coordinated restart; open issue #444 reports a migration marked applied without running.
- Installs cleanly on Rails 8.1.4; separate SQLite DB works; per-request SQL attribution is correct under `isolation_level = :fiber`; Solid Queue jobs are recorded (`track_jobs`, off by default).
- Child-fiber gap: SQL inside `Async::Helpers.with_semaphore` children is dropped from the job's record (1 of 7 queries captured). `PipelineRunner` and `EmailsFetcher` use that helper, so runs would show total time but almost no per-step SQL.
- LLM calls are invisible: it listens for `request.net_http`, which nothing in our bundle emits.
- 0.5.0 does not record requests whose controller raises (fixed in 0.5.1.pre.1).
- Needs `config.enabled = !Rails.env.test?` (CI's `db:schema:load` won't create its tables) and adds another SQLite file to deploy and back up.

## Why Faraday instrumentation

RubyLLM's OpenTelemetry subscriber does not span `request.ruby_llm`, so without Faraday there is no HTTP span at all. The Faraday tracer sits inside RubyLLM's retry middleware, giving one span per attempt under a `chat` span that covers all attempts: that is how retries and backoff show up. It also traces Gmail and Drive (google-apis-core sends its requests through Faraday) and googleauth token refreshes, which otherwise have no span; email fetching is a large part of a pipeline run.

Recorded: method, host, path and status only. The query is stripped by `Telemetry::SpanRedaction`; no headers or bodies are recorded, and API keys travel in headers (Gemini: `x-goog-api-key`). Paths keep Gmail message and Drive file ids (opaque, no content). Outbound requests carry a `traceparent` header, so Google and the LLM providers receive our trace ids.

## Routes and exceptions

- `/up` (load-balancer health polling) is untraced: Rack `untraced_endpoints`.
- Exception events keep the class and the stack frames (`exception.stacktrace`), never the message.

## Pipeline and step names

Pipeline and step names are user-written configuration, not email content. They appear in span names (`invoke_workflow Pipeline <name>`, `ruby_llm.workflow_step <name>`), in the `gen_ai.workflow.name` / `ruby_llm.workflow.step.name` attributes, and in `ruby_llm_usages.workflow_name` / `step_name`.

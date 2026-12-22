# Telemetry (OpenTelemetry)

Request and pipeline-run traces; decisions and rationale in [ADR 0022](adr/0022-opentelemetry-telemetry.md) (GH #269; backend/Kamal deploy follows #213).

## Setup (`config/initializers/opentelemetry.rb`)
SDK configures in all envs; OTLP HTTP/protobuf export activates only when `!Rails.env.test? && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"]` (e.g. `http://localhost:4318`).

| Variable | Effect |
|---|---|
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Enables OTLP export (ignored in `test`). |
| `OTEL_SERVICE_NAME` | Service name (default `pipelines`). |
| `OTEL_TRACES_EXPORTER` | Pinned to `none`; exporter is attached explicitly. |

Specs attach an in-memory exporter (`spec/support/opentelemetry.rb`: `otel_spans`, `otel_span_named`, `otel_ancestors`).

## Traced surface
- Rack (`/up` excluded), ActionPack, Active Job (`span_naming: :job_class`), Faraday (outbound LLM retries + Gmail/Drive/googleauth; sends `traceparent`), `RubyLLM::OpenTelemetry` (`content: false`).
- Per-statement `sql` spans via `Telemetry::SqlSpans` (only inside active traces; operation + query name only).
- `Async::Helpers.with_semaphore` / `with_barrier` propagate context into child fibers.
- User-configured pipeline/step names appear in span names, `gen_ai.workflow.name` / `ruby_llm.workflow.step.name`, and `ruby_llm_usages.{workflow_name,step_name}`.

## Never recorded (guarded by `spec/telemetry/`)
- SQL text, bound values, job args, request/response bodies, prompts, model output, headers.
- Exception messages: `Telemetry::SpanRedaction` records only `exception.type` and `exception.stacktrace` (from `backtrace`).
- Query strings: `Telemetry::SpanRedaction` replaces `url.query` with `[FILTERED]` and strips queries from `http.target`, `http.url`, `url.full` (paths retain opaque Gmail/Drive ids).

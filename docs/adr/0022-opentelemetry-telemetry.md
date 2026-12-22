# ADR 0022: OpenTelemetry telemetry, content-free

## Status
Accepted (GH #269, first PR: propagation spike and initializer). The Prosopite part is a decision for the later PR of the same issue.

## Context
Pipeline runs fan out into parallel `Async` fibers, call LLMs over Faraday and run SQL on SQLite. The issue asks for traces of a run (job, steps, SQL, LLM calls) and of requests. The data is personal (email bodies, OAuth codes), so a span must never carry it. The spike checked the claims U1 to U12 against the gem sources; results are in [the plan](../plans/gh-269-integrate-telemetry-dashboard.md#spike-results).

## Decision
- **OpenTelemetry SDK in every environment, exporter only when asked.** `config/initializers/opentelemetry.rb` exports over OTLP only if `!Rails.env.test? && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"]`. The exporter is built by hand and `OTEL_TRACES_EXPORTER` is pinned to `none`, so the SDK's default (`otlp`) never applies, and the test env builds none. Specs attach an in-memory exporter (`spec/support/opentelemetry.rb`).
- **Instrumentations:** Rack, ActionPack, Active Job (`span_naming: :job_class`), Faraday (no HTTP span otherwise; one span per retry attempt; covers Gmail/Drive through google-apis-core; paths keep opaque message and file ids; outbound requests carry `traceparent`), and `RubyLLM::OpenTelemetry.enable(content: false)` for `chat`, `invoke_workflow` and tool spans. No bridge from `/ruby_llm/` notifications is needed.
- **SQL spans are our own** (`Telemetry::SqlSpans`, from `sql.active_record`). The `active_record` instrumentation has ORM spans only; the third-party `sqlite3` instrumentation (0.1.0) wraps `SQLite3::Database#execute`, which Rails' prepared statements bypass. The span has the operation and Rails' query name, never the statement, because even an obfuscated statement is a text we do not control. Queries outside a trace get no span.
- **Async propagation by patch, not the `traces` backend.** OpenTelemetry keeps its context in a `Fiber` ivar, which `Async` children do not inherit. `Async::Helpers.with_semaphore` and `with_barrier` capture `OpenTelemetry::Context.current` before the reactor starts and attach it in every child. The `traces-backend-open_telemetry` gem would also pass the context, but adds an `async.task` span between every parent and child, and is selected by the `TRACES_BACKEND` environment variable, read when `traces` loads.
- **Nothing sensitive on a span:**
  - `Telemetry::SpanRedaction` (prepended to the SDK `Span` and `Tracer`) replaces `Span#record_exception`, keeping `exception.type` and the stack frames as `exception.stacktrace` (built from `backtrace`, never `full_message`). The message is dropped: it can hold SQL literals or email text. An exception that was never raised has no stacktrace.
  - `/up` is untraced (Rack `untraced_endpoints`).
  - The same module rewrites `url.query` to `[FILTERED]` and strips the query from `http.target`, `http.url` and `url.full` where attributes are written (Rack has no option for this). A span processor cannot do it: `on_finishing` runs under the span's lock, so a write from it deadlocks.
  - Active Job spans carry no arguments (checked in the spec).
- **Layer:** `lib/async` and `lib/telemetry` join `infra` in `Archspec.rb` ([ADR 0011](0011-archspec-layers.md)). The initializer loads `lib/telemetry` with `require_relative` because `lib/` is not autoloadable while initializers run.
- **Runtime N+1 detection (Prosopite in production), planned for step 4:** log-only. It never raises, never logs `queries` (raw SQL), logs the normalized fingerprint, and adds a span event. It is not part of this PR.

## Consequences
- A trace shows the job, then each parallel action, its SQL and its LLM calls under one trace id.
- `Async::Helpers` depends on OpenTelemetry. Code that creates fibers or threads by hand has to carry the context itself.
- Redaction patches SDK methods (`Span#record_exception`, `#set_attribute` and `#[]=`, `#add_attributes`, `Tracer#start_span`; the `set_attribute` override carries an inline archspec suppression of `naming.forbidden`, as the SDK's own method name is fixed); an SDK upgrade needs the spec in `spec/telemetry/` to stay green.
- Fork safety of the batch exporter (U8) holds in the SDK source (it resets per pid) but has not been run under `bin/jobs` or Falcon yet.

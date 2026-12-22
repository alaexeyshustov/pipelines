# ADR 0022: OpenTelemetry telemetry, content-free

## Status
Accepted (GH #269: propagation, usage workflows, initializer). Prosopite-in-production and backend/Kamal deploy remain follow-up PRs of GH #269.

## Context
Pipeline runs fan out across parallel `Async` fibers, call LLMs via Faraday, and query SQLite on personal email/document data. Traces must link jobs, steps, SQL, and HTTP/LLM calls without ever recording email bodies, SQL literals, OAuth codes, or prompts.

## Decision
- **Opt-in export:** `config/initializers/opentelemetry.rb` configures the SDK in all envs, pins `OTEL_TRACES_EXPORTER=none` (avoiding implicit default export), and builds an OTLP exporter only when `!Rails.env.test? && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"]`. Specs use an in-memory exporter (`spec/support/opentelemetry.rb`).
- **Instrumentations:** Rack (`/up` untraced), ActionPack, Active Job (`span_naming: :job_class`, no arguments), Faraday (required because `RubyLLM::OpenTelemetry` omits `request.ruby_llm`; gives one span per retry attempt plus Gmail/Drive/googleauth HTTP; sends `traceparent`), and `RubyLLM::OpenTelemetry.enable(content: false)`.
- **Custom SQL spans (`Telemetry::SqlSpans`):** Subscribes to `sql.active_record` inside active traces only, recording operation and query name — never SQL text. Rejected contrib `active_record` (ORM spans only) and third-party `sqlite3` 0.1.0 (wraps `Database#execute`, which Rails prepared statements bypass).
- **Async propagation in `Async::Helpers`:** `OpenTelemetry::Context` stores state in a per-`Fiber` ivar not inherited by `Fiber.new` children. `with_semaphore` and `with_barrier` capture/attach context directly. Rejected `traces-backend-open_telemetry` (adds extra `async.task` spans breaking direct parent links and depends on `TRACES_BACKEND`).
- **Span redaction (`Telemetry::SpanRedaction`):** Prepended to SDK `Span` and `Tracer` because no Rack/SDK config strips query strings (`url.query`, `http.target`, `http.url`, `url.full`) or exception messages (`Span#record_exception` stores `exception.message` and `full_message`), and a span processor deadlocks under `on_finishing`'s span lock. Keeps only `exception.type` and `backtrace`.
- **Usage workflows (`Orchestration::UsageWorkflow`):** One `RubyLLM.workflow` per run (`pipeline-run-<id>`) and one `workflow.step` per pipeline step (`step-<id>`). No nested step per action because `ruby_llm_usages` stores only the innermost step id (per-action cost is reachable via `chat_id`). Resumed runs reuse the same workflow id; `workflow.ruby_llm` and `workflow_step.ruby_llm` are filtered out of `ruby_llm-monitoring` so failing step exceptions aren't stored. `Evaluation` experiments keep `UsageScope`.
- **Layer:** `lib/async` and `lib/telemetry` sit in `infra` ([ADR 0011](0011-archspec-layers.md)); initializer uses `require_relative` because `lib/` isn't autoloadable during boot.
- **Planned (step 4 of #269):** Production Prosopite will be log-only (`rails_logger = false`, never logging raw `queries`, catching `finish` errors), emitting normalized fingerprint + span event.
- **Rejected:** Rails Pulse (pre-1.0, drops SQL inside `Async` child fibers, misses Faraday LLM calls, adds a second SQLite DB).

## Consequences
- `Async::Helpers` depends on OpenTelemetry; hand-spawned fibers/threads must propagate context themselves.
- `SpanRedaction` patches SDK internals (`set_attribute` carries an inline archspec `naming.forbidden` suppression); keep `spec/telemetry/` green on SDK upgrades.
- `BatchSpanProcessor#reset_on_fork` handles forks in SDK source, still unverified live under `bin/jobs` and Falcon.

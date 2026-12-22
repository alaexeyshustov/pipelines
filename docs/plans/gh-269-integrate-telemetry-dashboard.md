# Plan: integrate telemetry (GH #269)

**Status:** planned, revised after architect review | **Branch:** `feat/gh-269-integrate-telemetry-dashboard`

## Scope split

#213 (Kamal on Hetzner) is still open; #255 (auth) and #284 (RubyLLM 2.2 usage columns) are done. The work splits into two phases:

- **Phase A, can land now (steps 1–4):** the Async propagation spike, usage workflows with cost per run and per step, the OpenTelemetry initializer with exporting off in tests, and runtime N+1 detection. Phase A's checks for auth on `/monitoring` and `/jobs` are already in place.
- **Phase B, waits on #213 (step 5):** choose the backend and exporter, fit them into Kamal, put the dashboard behind auth, write the runbook.

**Decided:** one issue. Phase A lands as three PRs (steps 1+3, step 2, step 4); #269 stays open until step 5 lands after #213.

## Facts checked in the code

| Fact | Source |
|---|---|
| `/monitoring` already requires login: `RubyLLM::Monitoring::ApplicationController.include Authentication`. A request spec covers it. `/jobs` inherits `::ApplicationController`. | `config/initializers/ruby_llm_monitoring.rb`, `spec/requests/monitoring_authentication_spec.rb`, `config/initializers/mission_control.rb` |
| RubyLLM 2.2.3 ships `RubyLLM::OpenTelemetry.enable(content: false)`. It needs `opentelemetry-api` and makes spans for `chat`, `embeddings`, `judgment`, `execute_tool`, `invoke_agent`, `invoke_workflow` and `ruby_llm.workflow_step`. Content is off by default. **The bridge from `/ruby_llm/` notifications in implementation note 2 already exists upstream.** | `ruby_llm-2.2.3/lib/ruby_llm/open_telemetry.rb`, `open_telemetry/attributes.rb` |
| `RubyLLM.workflow` / `Workflow#step` keep their context in `Fiber[...]` storage (`Support::Instrumentation.with_workflow`). Usage rows take the innermost step. RubyLLM HTTP goes through Faraday. | `ruby_llm-2.2.3/lib/ruby_llm/workflow.rb`, `support/instrumentation.rb`, `accounting/usage.rb` |
| `Async::Task` creates its fiber with `Fiber.new(annotation:)`, which copies the parent's fiber storage by default. Async 2.46 has a `Traces::Provider(Async::Task)` that passes `Traces.current_context` to child tasks, but only when `Traces.active?`, meaning the `traces` gem with a backend. Neither `traces` nor any `opentelemetry-*` gem is in `Gemfile.lock`. | `async-2.46.0/lib/async/task.rb:526`, `lib/traces/provider/async/task.rb` |
| In a pipeline, **steps run one after another** and **the actions inside a step run in parallel** (`Async::Helpers.with_semaphore(concurrency: 10)`). `EmailsFetcher` nests another `with_semaphore` inside an action. | `lib/orchestration/pipeline_runner.rb:131`, `lib/orchestration/executors/emails_fetcher.rb:35` |
| Prosopite 2.5.0 is in the `:test` group only. Its scan state is in `Thread.current[]` and `Fiber[]`, so child fibers on the same thread join the parent's scan. A nested `scan` does nothing. It sends `n_plus_one_queries.prosopite` (payload: `queries`, `call_stack`, `duration_ms`, `fingerprint`, `context`). Its log message contains the **raw queries**. `rails_logger` defaults to on when no other logger is set. If fingerprinting fails it calls `raise q`, **raising with the SQL text even when `raise = false`**. `sample_rate=` exists. `Prosopite::Middleware::Rack` scans each request. | `prosopite-2.5.0/lib/prosopite.rb` (lines 110–150, 225–262, 330–348, 396, 547) |
| The production server is Falcon (`bin/docker-entrypoint`) with `isolation_level = :fiber`. Jobs run in the separate `bin/jobs` process (Solid Queue). The database is SQLite. | `config/initializers/falcon.rb`, `Procfile.dev`, `db/structure.sql` |
| `ruby_llm_usages` already has `workflow_id/name/step_id/step_name` and the index on `workflow_id`. | `db/structure.sql:230,235` |
| The pattern to follow for cost queries is `Evaluation::ExperimentUsageQuery` in `app/services`. `lib/orchestration` may not touch ActiveRecord (`orchestration_runtime`). | `app/services/evaluation/experiment_usage_query.rb`, `Archspec.rb` |
| `docs/research/rails-pulse.md`, which the issue cites, **does not exist**. | `ls docs/research` |
| `lib/async/` is in no Archspec layer. The next free ADR number is 0022. | `Archspec.rb`, `docs/adr/` |

## Unverified OpenTelemetry claims (check against primary sources in step 1)

| # | Claim (from the issue, or assumed by this plan) | Where to check |
|---|---|---|
| U1 | Rails, Active Job, **SQL** and outbound HTTP spans form one trace. The SQL part is doubtful on **SQLite**: contrib has `pg`/`mysql2`/`trilogy` instrumentations, and it is unclear whether `active_record` instrumentation gives per-statement spans or only ORM-level spans. | opentelemetry-ruby-contrib READMEs: `instrumentation/active_record`, `active_support`, `rails` |
| U2 | `OpenTelemetry::Context` storage is `Fiber[]` (copied into Async children) and not fiber-local `Thread.current[]`. | opentelemetry-ruby `api/lib/opentelemetry/context.rb` for the locked version |
| U3 | A `traces` backend for OpenTelemetry exists, is maintained, and makes Async's built-in propagation work. | socketry `traces` gem docs; the backend gem's name and README |
| U4 | Faraday instrumentation gives a client span for every RubyLLM request, with no API key in the attributes (Gemini uses the `x-goog-api-key` header, which was checked). | `instrumentation/faraday` README (which headers and URL parts are recorded) |
| U5 | SQL statements can be omitted or obfuscated (`db_statement: :omit/:obfuscate`, or the equivalent) for whatever produces SQL spans. | Same READMEs as U1 |
| U6 | Active Job spans don't record job arguments by default. | `instrumentation/active_job` README |
| U7 | Rack/ActionPack spans can leave out query strings (`/settings/email_connectors/oauth_callback?code=...`). | `instrumentation/rack` README (`url.query`, `untraced_endpoints`, allowed request headers) |
| U8 | `BatchSpanProcessor` keeps working after Solid Queue forks its workers and after Falcon forks its container workers. | SDK `batch_span_processor.rb` (fork / pid handling) |
| U9 | `OTEL_TRACES_EXPORTER=none` (or `SDK.configure` with no exporter) means no export in tests, while an in-memory exporter can still be attached for specs. | SDK README, env var spec |
| U10 | The gems install and run on Ruby 4.0 with Rails 8.1.4. | `gem install` in the spike |
| U12 | Rack, ActionPack and Active Job instrumentation record exceptions on spans (`exception.message`); `ActiveRecord::StatementInvalid` messages carry SQL literals and action errors can carry email text. Can message recording be turned off, or the message dropped/redacted (e.g. a span processor)? | `instrumentation/rack`, `action_pack`, `active_job` READMEs; SDK `Span#record_exception` |
| U11 | (Phase B) Datadog accepts OTLP; Jaeger/Tempo fits on the Hetzner box as a Kamal accessory. | Vendor docs |

### What the spike must prove

Each item below is an RSpec example using an in-memory span exporter.

1. A span opened in `PipelineRunJob` is the parent of spans created inside `Async::Helpers.with_semaphore` children, including the nested semaphore in `EmailsFetcher` (U2/U3). If not, a capture/restore patch in `Async::Helpers` makes it so.
2. A query run inside those children produces a SQL span under the job's trace on SQLite, with no literal values in it (U1/U5).
3. `RubyLLM::OpenTelemetry` `chat` spans and Faraday HTTP spans nest under the action's span (U4).
4. Job spans have no arguments, and request spans have no query string (U6/U7).
4a. A job raising `ActiveRecord::StatementInvalid` with `'secret'` in its message leaves no `secret` in any span event or attribute (U12).
5. When `n_plus_one_queries.prosopite` fires at the end of a request and of a job, the request or job span is still current, so a span event lands on it.
5a. Two concurrent request fibers on one Falcon thread don't share a Prosopite scan or an OpenTelemetry context.
6. Fork behaviour (U8) is checked by hand with `bin/jobs` and `falcon serve` and recorded in the spike notes.

If item 1 or 2 can't be met, stop and reconsider the tool before step 3 (decided).

## Spike results

Checked on 2026-12-21 against the installed gems (Ruby 4.0.9, Rails 8.1.4.1): api 1.12.0, sdk 1.14.0, exporter-otlp 0.37.1, rack 0.32.0, action_pack 0.19.0, active_job 0.13.0, faraday 0.33.0, active_record 0.13.0, active_support 0.12.1, sqlite3 0.1.0, traces 0.18.2, traces-backend-open_telemetry 0.4.0. Sources are gem files under `/bundle/ruby/4.0.0/gems/` and the downloaded gem contents.

| # | Result | Source |
|---|---|---|
| U1 | **Replaced.** `active_record` instrumentation makes ORM spans only (`Model#update`, `#destroy`, ...), no SQL. The `sqlite3` instrumentation (0.1.0, third-party, GitHub `6temes`) wraps `SQLite3::Database#execute/query`, which Rails' prepared statements bypass. SQL spans come from our own `sql.active_record` subscriber (`Telemetry::SqlSpans`): one `sql` span per statement on SQLite, in the job's trace. Rack, ActionPack, Active Job and Faraday spans form the same trace (spec). | `opentelemetry-instrumentation-active_record-0.13.0/lib/.../patches/persistence.rb`; `opentelemetry-instrumentation-sqlite3-0.1.0/lib/.../patches/database.rb`; `lib/telemetry/sql_spans.rb` |
| U2 | **False.** Context is `Fiber.attr_accessor :opentelemetry_context`, a per-fiber ivar that `Fiber.new` children don't inherit. | `opentelemetry-api-1.12.0/lib/opentelemetry/context.rb:11,121,134` |
| U3 | **Half true.** `traces-backend-open_telemetry` 0.4.0 exists and Async's `Traces::Provider(Async::Task)` would use it (`Traces.with_context(Traces.current_context)`), but it wraps every child in an `async.task` span, so a child span's parent is that span, not the caller's (the specs require the caller's span as parent); it is also selected by `TRACES_BACKEND`. Not used. Patch in `Async::Helpers` instead. | `traces-backend-open_telemetry-0.4.0/lib/traces/backend/open_telemetry/interface.rb`; `async-2.46.0/lib/traces/provider/async/task.rb`; `traces-0.18.2/lib/traces/config.rb`. Not run with the backend. |
| U4 | **True, with a gap.** Faraday gives one client span per request (spec, no key in it). `url.full`/`http.url` keep the query (`cleanse_url` strips userinfo only), so `SpanRedaction` strips it. **Decision met (architect review):** kept, since RubyLLM spans no HTTP request (`request.ruby_llm` is not in `OPERATIONS`), the tracer gives one span per retry attempt, and Gmail/Drive (google-apis-core) and googleauth go through Faraday. | `opentelemetry-instrumentation-faraday-0.33.0/.../stable/tracer_middleware.rb:51`; `opentelemetry-common-0.25.2/.../utilities.rb` |
| U5 | **Replaced.** The `sqlite3` instrumentation has `db_statement: :omit/:include/:obfuscate`, but is not used (U1). Our span records the operation and Rails' query name only; spec: no literal from `where(name: ...)` or `select_value("SELECT 'secret-literal'")`. | `opentelemetry-instrumentation-sqlite3-0.1.0/.../instrumentation.rb:21`; `spec/telemetry/opentelemetry_config_spec.rb` |
| U6 | **True.** The Active Job attribute mapper records ids, queue and priority only; spec: no argument values. Job span names need `span_naming: :job_class` (default `:queue`). | `opentelemetry-instrumentation-active_job-0.13.0/lib/.../mappers/attribute.rb`, `instrumentation.rb:57` |
| U7 | **False.** Rack (stable semconv, the default) records the raw `QUERY_STRING` as `url.query`, and `http.target` (old/dup) with the query; no option leaves it out (`url_quantization` changes only the span name). ActionPack adds `url.query` filtered by `config.filter_parameters`, which does not include `code`. `Telemetry::SpanRedaction` rewrites them where attributes are written (a span processor deadlocks: `on_finishing` runs under the span lock). | `opentelemetry-instrumentation-rack-0.32.0/lib/.../middlewares/stable/tracer_middleware.rb:134`, `instrumentation.rb:24-33`; `action_pack-0.19.0/.../handlers/action_controller.rb:46` |
| U8 | **True in source, not run.** `BatchSpanProcessor#reset_on_fork` compares `Process.pid` and restarts the export thread. Not checked by hand with `bin/jobs` or `falcon serve`. | `opentelemetry-sdk-1.14.0/lib/.../export/batch_span_processor.rb:174-183` |
| U9 | **True.** With explicit span processors the SDK ignores `OTEL_TRACES_EXPORTER`; `none` yields no env exporter. A booted test process with `OTEL_EXPORTER_OTLP_ENDPOINT` pointing at a local socket never connects (spec). The in-memory exporter is attached by `spec/support/opentelemetry.rb`. | `opentelemetry-sdk-1.14.0/lib/.../configurator.rb:204-215`; `spec/telemetry/opentelemetry_config_spec.rb` |
| U10 | **True.** The gems install and the suite for them runs on Ruby 4.0.9, Rails 8.1.4.1. | `bundle install`; `bundle exec rspec spec/telemetry` |
| U11 | Phase B, not checked. | |
| U12 | **False as asked, solved by patch.** Every instrumentation calls `Span#record_exception`, which stores `exception.message` and a `full_message` stacktrace (which also contains the message); no setting turns that off. `Telemetry::SpanRedaction` is prepended to `OpenTelemetry::SDK::Trace::Span` and keeps `exception.type` only. | `opentelemetry-sdk-1.14.0/lib/.../trace/span.rb:195`; `opentelemetry-api-1.12.0/lib/.../trace/tracer.rb:39` |

What the spike proved (items of "What the spike must prove"): 1 (propagation, with `with_semaphore`, `with_barrier`, the nested semaphore and a real `PipelineRunner`), 2 (SQL span under the action span, no literal), 3 (chat span under the action, Faraday span with it), 4/4a (no job arguments, no exception message, no query string), 5/5a (the span stays current when Prosopite finishes; two concurrent fibers keep their scans and spans apart). Item 6 (fork by hand) was not run. Not green yet: the two `PipelineRunJob` span-tree examples in `opentelemetry_config_spec.rb`, which need step 2's `UsageWorkflow`.

## Decisions

- **Usage workflow seam (`lib/orchestration/usage_workflow.rb`, modelled on `Evaluation::UsageScope`):** `UsageWorkflow.run(pipeline_run) { }` and `UsageWorkflow.step(step) { }` wrap `RubyLLM.workflow` / `Workflow#step`; the step finds its workflow through RubyLLM's fiber context, so `process_step` gets no new argument. `UsageWorkflow.run_id(run)` and `UsageWorkflow.step_id(step)` are the only place the id format is built; `PipelineRunUsageQuery` uses them too. Calling `RubyLLM` from `lib/orchestration` is allowed (only `forms` bans it), so no port is needed. `Busy` and `Superseded` must propagate unchanged through `Workflow#run`.
- **Workflow granularity:** one `RubyLLM.workflow` per run, named `"Pipeline #{pipeline.name}"` with `id: "pipeline-run-#{run.id}"`. One `workflow.step(step.name, id: "step-#{step.id}")` per pipeline step. Parallel actions are child fibers of the step, so they inherit the step context. There is no step per action: usage rows store only the innermost step, so a nested action step would lose the pipeline-step id, and cost per action is already reachable through `chat_id`.
- **Resumed runs** reuse the same workflow id, so the cost adds up across attempts. Single-step runs are their own `PipelineRun`, so they get their own id.
- **The cost query lives in `app/services/orchestration/pipeline_run_usage_query.rb`**, modelled on `ExperimentUsageQuery`. `lib/orchestration` may not use ActiveRecord.
- **Query result:** `PipelineRunUsageQuery` returns `Result = Data.define(:by_run, :by_step)`; `by_run` is keyed by run id, `by_step` by `[run_id, step_id]` (a `step-<id>` repeats in every run of a pipeline). Both default to `EMPTY`; no raise (`.agents/rules/services.md`).
- **Components never query:** controllers call the query once. `RunDetailCardComponent.new(run:, usage:)`; `StepsRunListComponent.new(..., usage_by_step:)` adds `usage:` to each step hash passed to `StepRunComponent`; index views get `@usage_by_run`. Same as `ExperimentsController#index` / `ExperimentDetailComponent`.
- **"Per pipeline over time"** becomes a cost column on the run history (`pipeline_runs#index`) and on `all_pipeline_runs#index`, filled by one grouped query per page.
- **Evaluation experiments keep `UsageScope` owners** and get no workflow. They already have `ExperimentUsageQuery`, and adding a workflow would change nothing visible.
- **LLM spans:** use `RubyLLM::OpenTelemetry.enable(content: false)` and build no notification bridge. Faraday instrumentation is added only if the spike shows its HTTP span adds timing that the gen_ai span lacks.
- **Exporting:** `config/initializers/opentelemetry.rb` configures the SDK in every environment. Tests export nothing (only an in-memory exporter, attached in `spec/support/opentelemetry.rb`). Development and production export only when `!Rails.env.test? && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"]`, with the exporter set explicitly (`SDK.configure` otherwise defaults to `OTEL_TRACES_EXPORTER=otlp`); the test env forces `OTEL_TRACES_EXPORTER=none`. `spec/support/opentelemetry.rb` attaches a `SimpleSpanProcessor` with the in-memory exporter and resets it after each example. Exception messages are dropped or redacted on spans (U12). Phase A therefore deploys nothing.
- **One Prosopite configuration for every environment:** a new `config/initializers/prosopite.rb` holds `ignore_queries` and `allow_stack_paths` (moved from `spec/support/prosopite.rb`), with `raise = false` and every built-in logger off (`rails_logger = false` set explicitly, because nil means on). `spec/support/prosopite.rb` keeps only `raise = true`, `sample_rate = 1.0` (so a local `PROSOPITE_SAMPLE_RATE` can't weaken the gate), the `pause_during("factory_bot.run_factory")` and the per-example scan hooks. The allowlist lives in one place and the test gate behaves as before.
- **The Prosopite gem moves out of `:test` into the default group.**
- **Scanning in production uses our own code, not `Prosopite::Middleware::Rack`:**
  - Core: `Telemetry::NPlusOneScan.call(context) { }` holds all the logic below. `Telemetry::NPlusOneScan::Middleware` (about 5 lines) builds the request context; `ApplicationJob` has `around_perform { |job, blk| Telemetry::NPlusOneScan.call("#{job.class.name} #{job.job_id}", &blk) }`.
  - It scans only when no scan is already running (`Prosopite.scan?`). Request and job specs therefore stay inside the per-example scan and keep raising.
  - It finishes only scans it started.
  - It catches any error from `Prosopite.finish` and logs only the error's class, never its message (the `raise q` path).
  - Request context is `"#{method} #{path}"`, with no query string. Job context is the job class plus the job id, with no arguments.
- **Reporting an N+1:** `Telemetry::NPlusOneReporter` subscribes to `n_plus_one_queries.prosopite` and logs one `warn` line with the context, query count, duration, Prosopite's normalized `fingerprint` and the first app frame. It never logs `queries`. It always calls `OpenTelemetry::Trace.current_span.add_event("prosopite.n_plus_one", attributes: {...})` with the same fields (a no-op span without an SDK, so no `defined?` branch). The subscriber is registered in `config/initializers/prosopite.rb`.
- **Placement:** `lib/telemetry/` and `lib/async/` go into the `infra` layer of `Archspec.rb` (`lib/async` references nothing above infra). Confirm with `archspec explain`. Amend ADR 0011's infra list (Decision, item 6) and `docs/architecture.md:48` to match.
- **ADR 0022** covers both OpenTelemetry and the Prosopite-in-production policy (log-only, no raw SQL), so step 4 doesn't land without its ADR. `docs/orchestration.md` records the `pipeline-run-`/`step-` usage convention and drops the stale "no usage owner" line (~109).
- **Auth:** Phase A adds no new Rails route. The existing `/monitoring` and `/jobs` login specs are the check. The tracing UI (Jaeger or Grafana) runs outside Rails, so its auth belongs to step 5.

## Steps

### 1. Spike: OpenTelemetry across Async fibers (red first, kept as regression specs)

- **Files:**
  - `Gemfile`: `opentelemetry-sdk`, plus the instrumentations chosen after the U-table checks. Possibly the `traces` backend (U3).
  - `spec/support/opentelemetry.rb`: in-memory exporter.
  - `spec/telemetry/async_propagation_spec.rb`.
  - If needed (prefer the `traces` backend, U3, if the spike shows it works), `lib/async/helpers.rb` (now `infra`) and `sig/lib/async/helpers.rbs`: capture `OpenTelemetry::Context.current` before spawning and restore it in the child, in both `with_semaphore` and `with_barrier`.
  - `Archspec.rb`: `lib/async/**/*.rb` into `infra` (if the patch lands); ADR 0011 and `docs/architecture.md` amended.
- **Red specs:** items 1–5a of "What the spike must prove", run against the real `Async::Helpers.with_semaphore` / `with_barrier` and a real `PipelineRunner` with a test executor (no doubles).
- **Acceptance:**
  - All examples are green.
  - Each U1–U10 and U12 row is ticked or replaced, with a link to its source, in a "Spike results" section added to this plan.
  - If item 1 or 2 fails, the spike stops and reports options.

### 2. Usage workflows: cost per run and per step

- **Files:**
  - `lib/orchestration/usage_workflow.rb` and `sig/lib/orchestration/usage_workflow.rbs` (the seam; see Decisions).
  - `lib/orchestration/pipeline_runner.rb` (application layer, `orchestration` component): wrap `run_claimed` in `UsageWorkflow.run` and `process_step` in `UsageWorkflow.step`.
  - `sig/lib/orchestration/pipeline_runner.rbs` and `sig/shims/ruby_llm.rbs` (`RubyLLM.workflow`, `RubyLLM::Workflow#step`).
  - `app/services/orchestration/pipeline_run_usage_query.rb` and `sig/app/services/orchestration/pipeline_run_usage_query.rbs` (application): `Result(by_run:, by_step:)`, `by_step` keyed by `[run_id, step_id]`, for any number of run ids, in one grouped query each; ids built via `UsageWorkflow`.
  - `app/controllers/orchestration/pipeline_runs_controller.rb` (`show`, `index`) and `all_pipeline_runs_controller.rb` (interface).
  - `app/components/orchestration/run_detail_card_component.*` (`usage:`), `steps_run_list_component.*` (`usage_by_step:`), `step_run_component.*` (cost per step from its step hash), and the run index views (`@usage_by_run`) (interface).
  - `docs/orchestration.md`.
- **Red specs:**
  - `spec/lib/orchestration/usage_workflow_spec.rb`: `run_id`/`step_id` formats; usage rows written in parallel `Async` children inside `UsageWorkflow.step` carry both ids (no doubles).
  - `spec/lib/orchestration/pipeline_runner_spec.rb`: `Busy` and `Superseded` still propagate unchanged through the workflow; usage rows written by two actions running in parallel in one step carry `workflow_id: "pipeline-run-<id>"` and that step's `workflow_step_id`. Use the existing cassette integration spec, or an executor that records a usage row.
  - `spec/services/orchestration/pipeline_run_usage_query_spec.rb`: totals, per-step split keyed by `[run_id, step_id]` (two runs of the same pipeline), runs without usage, and only `status: "succeeded"` counted, as `ExperimentUsageQuery` does.
  - `spec/requests/orchestration/pipeline_runs_spec.rb` and `all_pipeline_runs_spec.rb`: cost shown on show and index, with no N+1 (the Prosopite gate).
  - Component specs for the two components.
- **Acceptance:** a run page shows tokens and cost for the run and for each step, including a step whose actions ran in parallel. Run lists show cost per run. `archspec check` passes, and `lib/orchestration` has no ActiveRecord.

### 3. OpenTelemetry initializer, exporting off in tests

- **Files:**
  - `Gemfile` / `Gemfile.lock`: the final gem set from step 1.
  - `config/initializers/opentelemetry.rb`:
    - service name, and the instrumentations from step 1;
    - SQL statements omitted or obfuscated (U5), no job arguments (U6), no query strings (U7);
    - `RubyLLM::OpenTelemetry.enable(content: false)`;
    - exception messages dropped or redacted on spans (U12);
    - the OTLP exporter set explicitly, only when `!Rails.env.test? && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"]`; the test env forces `OTEL_TRACES_EXPORTER=none`.
  - `spec/support/opentelemetry.rb` (`SimpleSpanProcessor` + in-memory exporter, `after { exporter.reset }`).
  - New `docs/telemetry.md`: setup, the env vars, what is never recorded, and the Rails Pulse findings in place of the missing research doc.
  - `docs/adr/0022-opentelemetry-telemetry.md` (also covers the Prosopite-in-production policy from step 4).
- **Red specs:**
  - `spec/telemetry/opentelemetry_config_spec.rb`:
    - nothing is exported in the test env, even with `OTEL_EXPORTER_OTLP_ENDPOINT` set;
    - a job raising `ActiveRecord::StatementInvalid` with `'secret'` leaves no `secret` in its span events;
    - a request to `GET /settings/email_connectors/oauth_callback?code=secret` produces a span with no `secret`;
    - a job span has no argument values;
    - a SQL span with a literal string has no literal in it;
    - a `PipelineRunJob` run gives job span → `invoke_workflow` → `ruby_llm.workflow_step` → SQL / `chat` spans, including the parallel actions.
  - `spec/requests/monitoring_authentication_spec.rb` and `route_authentication_spec.rb` stay green, with no changes.
- **Acceptance:** with a local collector (`OTEL_EXPORTER_OTLP_ENDPOINT` set in development), a pipeline run and a page view each show as a trace. `COVERAGE=true bundle exec rspec` gives the same results and speed as before; the suite must not slow down by more than the noise. No new route is added.

### 4. Runtime N+1 detection (log-only in development and production)

- **Files:**
  - `Gemfile`: `prosopite` moves to the default group.
  - `config/initializers/prosopite.rb` (shared allowlist, `raise = false`, built-in loggers off, `sample_rate` from `PROSOPITE_SAMPLE_RATE`, default 1.0).
  - `spec/support/prosopite.rb`, trimmed.
  - `lib/telemetry/n_plus_one_scan.rb` (core `call(context)`) and `lib/telemetry/n_plus_one_scan/middleware.rb` (Rack), `lib/telemetry/n_plus_one_reporter.rb` (subscriber), in the `infra` layer.
  - `sig/lib/telemetry/*.rbs`.
  - `config/application.rb`: insert the middleware inside the OpenTelemetry Rack span.
  - `app/jobs/application_job.rb`: `around_perform` (application layer).
  - `Archspec.rb`: add `lib/telemetry/**/*.rb` to `infra`; ADR 0011 and `docs/architecture.md` amended.
  - `.agents/rules/specs.md`: say that the allowlist now lives in `config/initializers/prosopite.rb`.
  - `docs/telemetry.md`.
- **Red specs:**
  - `spec/lib/telemetry/n_plus_one_scan_spec.rb` (examples marked `prosopite: false` so the outer gate is off), against the core `call` and, for the request context, the middleware:
    - an N+1 in a Rack app logs one `warn` line with the context and fingerprint, and does not raise;
    - a query with the literal `'secret@example.com'` leaves no such text in the log;
    - an N+1 inside `Async::Helpers.with_semaphore` children of a job is logged against the job;
    - a stubbed `Prosopite.finish` that raises `RuntimeError, "SELECT ... 'secret'"` is logged as `RuntimeError` only, and the response is still 200;
    - inside a scan that is already running, the scan neither starts nor finishes one;
    - a job's `around_perform` uses `"<JobClass> <job_id>"` as context, with no arguments.
  - `spec/lib/telemetry/n_plus_one_reporter_spec.rb`: a span event `prosopite.n_plus_one` lands on the current span (in-memory exporter).
  - A gate regression example: an N+1 in a request spec still raises `Prosopite::NPlusOneQueriesError`, and `Prosopite.sample_rate` is `1.0` in tests regardless of `PROSOPITE_SAMPLE_RATE`.
- **Acceptance:**
  - In development, an N+1 shows in `log/development.log` and on the trace as a span event, and never as an exception.
  - Tests still raise.
  - `git grep` finds no allowlist patterns in `spec/support/prosopite.rb`.
  - `RAILS_ENV=test bundle exec archspec reflect` is re-run because the Gemfile and config changed.

### 5. (Waits on #213, separate issue) Backend, exporter, Kamal, dashboard auth

- **Files:** `config/deploy.yml` (from #213): the collector or backend as a Kamal accessory, or the Datadog agent. Also `OTEL_*` secrets in `.kamal/secrets`, the tracing UI behind auth (kamal-proxy basic auth, or published only on the private network), the deploy runbook, and `docs/telemetry.md`.
- **Red specs:** none in RSpec; a smoke checklist in the runbook. If a Rails route is added, a request spec for login on it.
- **Acceptance:** a `PipelineRunJob` trace and a request trace from production can be seen in the backend. The UI can't be reached without auth. Retention and disk use are written down.

## Requirement map

| Issue item | Step |
|---|---|
| Impl 1: Async propagation spike | 1 |
| Impl 2: LLM HTTP spans / notification bridge | 1 (verify), 3 (`RubyLLM::OpenTelemetry`; no bridge needed) |
| Impl 3: backend and Kamal | 5 |
| Impl 4: gems, initializer, no export in tests, no SQL values or job args | 3 |
| Impl 5: dashboard behind auth; `/monitoring` auth | already done for `/monitoring` and `/jobs` (checked in step 3); tracing UI in 5 |
| Impl 6: usage workflows, run, step, per pipeline over time, eval decision | 2 (and Decisions) |
| Impl 7: runtime N+1 detection | 4 |
| Impl 8: docs and runbook | 2, 3, 4 (`docs/`), 5 (runbook) |
| Acceptance: run trace with steps, SQL and LLM spans incl. parallel | 1, 3 (5 for the dashboard) |
| Acceptance: request traces | 3 (5 for production) |
| Acceptance: tokens and cost per run and step incl. parallel | 2 |
| Acceptance: dashboard needs auth; suite unaffected | 3, 5 |
| Acceptance: N+1 logged in dev and prod and on the trace; test gate still raises | 4 |

## Checks

- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop` and `bundle exec archspec check --check-todo`
- `RAILS_ENV=test bundle exec archspec reflect` (steps 1, 3, 4: Gemfile and config change)
- `bundle exec rbs -r optparse validate`, `bundle exec steep check`, `bundle exec bin/rbs_audit coverage --threshold=90` (new sigs: `lib/telemetry`, the usage query, shims)
- `bundle exec rigor check`
- `bundle exec brakeman --no-pager` and `bundle exec bundle-audit check --update` (new gems)
- Not touched: `.sandbox/test`, JS lint.

## Open questions

1. ~~Splitting the issue~~ **Decided:** keep one issue; #269 closes only after step 5 (after #213). Phase A still lands as separate PRs.
2. ~~Prosopite in production~~ **Decided:** scan every request and job for now; `PROSOPITE_SAMPLE_RATE` (default 1.0) can turn it down.
3. ~~If the spike fails~~ **Decided:** reconsider the tool (stop after the spike and report back).
4. **Cost per pipeline over time:** a cost column on run lists (proposed), or also a chart or totals per period on the pipeline page?
5. **Backend (step 5):** self-hosted Jaeger or Tempo on the Hetzner box, or Datadog. The issue rejects paid SaaS elsewhere because email content would leave the box, so Datadog contradicts that unless spans are proven content-free.
6. ~~Workflow id format~~ **Decided:** `pipeline-run-<id>`, steps `step-<step.id>`.

## Risks

- **SQL leaking from Prosopite.** Prosopite's built-in loggers and its fingerprint error path (`raise q`) both carry raw SQL. This is handled by turning every built-in logger off and catching errors around `finish`. A Prosopite upgrade could add new paths; pin it, and keep the leak spec.
- **Exception messages in spans** (U12): SQL literals and email text via `record_exception`. Specs in steps 1 and 3 guard this.
- **Query strings and job arguments in spans** (U6/U7): the OAuth `code` and email ids. Specs in step 3 guard this.
- **Fork safety** of the export thread under Solid Queue and Falcon (U8): spans could be lost silently in production.
- **Prosopite's call-stack capture** on every query could slow things down in production (open question 2).
- **Moving the allowlist out of `spec/support`** changes where `.agents/rules/specs.md` points people.
- **New `workflow.ruby_llm` events in `/monitoring`:** ruby_llm-monitoring stores every `/ruby_llm/` event, so workflow and step events will start appearing there. Workflow events would carry exception messages (a failing step's message), so the initializer filters `workflow.ruby_llm` and `workflow_step.ruby_llm` out of ruby_llm-monitoring.
- **Pre-1.0 instrumentations on Ruby 4.0** (U10) could hold back future upgrades.

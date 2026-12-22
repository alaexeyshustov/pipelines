# ADR 0011: Enforce layer order with ArchSpec

## Status
Accepted (GH #170; amended by [ADR 0020](0020-persistence-layer-and-service-results.md) and [ADR 0022](0022-opentelemetry-telemetry.md)).

## Context
Layer boundaries were convention only and violations crept in (models enqueuing jobs or probing email adapters). ArchSpec enforces dependency direction mechanically in CI and pre-commit.

## Decision
- Ordered `:layered` preset in `Archspec.rb` (each layer may depend only on itself and lower layers):
  1. `interface`: `app/controllers`, `app/components`, `app/helpers`
  2. `application`: `app/services`, `app/forms`, `app/jobs`, `lib/orchestration`, `lib/evaluation`, `lib/tasks/**/*.rake`
  3. `tools`: `app/tools` (invoked by agents, calls models/`Emails`, never reaches back into services/orchestration)
  4. `persistence`: `app/repositories` ([ADR 0020](0020-persistence-layer-and-service-results.md))
  5. `domain`: `app/models`
  6. `infra`: `lib/emails`, `lib/embeddings`, `lib/async`, `lib/telemetry` ([ADR 0022](0022-opentelemetry-telemetry.md))
- Component rules: `orchestration` cannot use `evaluation` (`Orchestration.prompt_resolver` is injected in an initializer); `orchestration_runtime` (`lib/orchestration`) cannot call AR query/write methods or reference `ActiveRecord`; `forms` cannot enqueue/deliver or reference `RubyLLM`/`Emails`/`Embeddings`; `models` cannot enqueue/deliver.
- Layer allowlists do not admit `:orchestration`/`:evaluation` (archspec 1.2 passes a reference if any owning component is allowed).
- `:ruby_conventions` forbids `get_`/`set_`/`is_` method names (private controller `set_*` filters exempted).
- `reflect :rails` captures runtime associations/validators into committed `archspec_facts/rails.yml` so CI runs `archspec check --check-todo` without booting Rails.
- Not adopted (GH #249): `descendants_of:` for `Data.define` (enforced by `App/ServiceMustDefineResult` cop) and a `views` component (views are mostly ViewComponents already in `interface`).

## Consequences
- Baseline `archspec_todo.yml` stays empty; `--check-todo` fails on stale entries.
- Model, association, validator, config, or `Gemfile` edits require running `RAILS_ENV=test bundle exec archspec reflect` in the same commit.

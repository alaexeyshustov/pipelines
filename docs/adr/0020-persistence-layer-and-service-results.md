# ADR 0020: Persistence layer for orchestration, result-returning services

## Status
Accepted (GH #230).

## Context
`lib/orchestration` called ActiveRecord directly everywhere, and `app/services` raised custom exceptions for expected failures despite `.agents/rules/services.md` preferring result objects.

## Decision
- **`persistence` layer (`app/repositories`):** Added between `tools` and `domain` in `Archspec.rb` ([ADR 0011](0011-archspec-layers.md)). Stateless modules wrap all DB reads/writes for `lib/orchestration` (`orchestration_runtime` forbids AR query/write calls on constants and referencing `ActiveRecord`; `App/NoActiveRecordInOrchestration` catches calls on records/relations/associations). Multi-call transactions use `ApplicationRepository.transaction` / `rollback!` / `ApplicationRepository::Error`. Scope is `lib/orchestration` only; services/forms/jobs/controllers keep using AR directly.
- **No explicit `raise` in `app/services`:** Services return `Result = Data.define(...)`; fallible services add `error:` and include `ServiceResult` (`success?`, `failure?`), rescuing expected library errors and returning the exception object (so callers can branch on class and jobs can re-raise for `retry_on`). `App/NoRaiseInService` forbids `raise`/`fail` outside `transaction` blocks / `ActiveRecord::Rollback`. `dry-monads` was rejected as unnecessary dependency/RBS overhead. `lib/orchestration` and `lib/evaluation` keep raising.

## Consequences
- Details live in `.agents/rules/{repositories,services}.md`.
- Unexpected bugs/DB errors still escape services; existing custom-shape services (`GistExportService`, `IngestEmailAttachments`) remain unchanged.

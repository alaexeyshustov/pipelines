# ADR 0019: Persistence layer for orchestration, result-returning services

## Status
Accepted (GH #230; follow-up to #211, where Carton was not adopted)

## Context

`lib/orchestration` called ActiveRecord directly (`where`, `create!`, `update!`, `transaction`, ...), so how it read and wrote records was spread over the runner, the executor and every pipeline step. `.agents/rules/services.md` said "expected failures are returned in the result; unexpected ones raise", but nothing enforced it, and services raised for expected failures (`GistUploader::ApiError`, `Document::TextExtractor::Unsupported`, `Email::InboxSync::Failure`, ...) that callers had to know to rescue.

## Decision

**Persistence layer.** `app/repositories` is a new ArchSpec layer, `persistence`, between `tools` and `domain`. It holds stateless modules (`ApplicationRepository`, `EmailRepository`, `DocumentRepository`, `ChatRepository`, `Orchestration::*Repository`, `Orchestration::AgentRunsQuery`). Orchestration reads and writes records only through them.

- Repositories take and return records and ids: models are still passed around as values, and reading an association (`action_run.step_action`) is allowed. Model finders and scopes the domain already defines (`Agent.named`) stay usable; raw query and write methods do not.
- Transactions: a repository method opens one when it writes several rows itself. A caller that needs several repository calls in one transaction wraps them in `ApplicationRepository.transaction`; an exception inside rolls back and propagates, `ApplicationRepository.rollback!` rolls back quietly. `ApplicationRepository::Error` names the errors a refused write raises, so callers do not reference `ActiveRecord`.
- Enforcement: ArchSpec checks calls only on receivers it can resolve, which means constants. The `orchestration_runtime` component (`lib/orchestration`) `cannot_call` the query and write methods on `ActiveRecord::Base` descendants and `cannot_reference_constants("ActiveRecord")`. Calls on records, relations and associations (`run.update!`, `step.step_actions.pluck`) are covered by the `App/NoActiveRecordInOrchestration` cop.
- Scope: `lib/orchestration` only. Services, jobs, forms and controllers keep using ActiveRecord directly.

**Services never raise.** A service's `Result` stays a `Data.define`. A service that can fail adds an `error` member and includes `ServiceResult` (`success?`, `failure?`). It rescues the library errors it expects at its `call` boundary, or builds its own error class for an expected failure, and returns the exception in `error` with the other members nil. The exception, not just its message, is returned, so a caller can tell its class, and a job can re-raise it to reach its `retry_on` (`Document::TagJob`, `Evaluation::SampleJob`).

- The `App/NoRaiseInService` cop forbids `raise`/`fail` in `app/services`. The only exception rolls a transaction back: `raise ActiveRecord::Rollback`, or any raise inside a `transaction` block.
- Scope: `app/services`. `lib/orchestration` and `lib/evaluation` entry points keep raising; an executor that fails the step still raises, as `ActionExecutor` expects.
- `dry-monads` was not adopted: it adds a dependency and RBS signatures, and the `Data.define` results (already enforced by `App/ServiceMustDefineResult`) suffice.

## Consequences

- New services that can fail follow the `ServiceResult` shape; callers check `result.error` instead of rescuing.
- Services that already returned failures in their own shape (`Interviews::GistExportService` with `ok`/`message`, `Document::IngestEmailAttachments` with `failed`) are unchanged.
- An unexpected error outside the rescued classes (a bug, a database error) still escapes a service; only the explicit `raise` is forbidden.
- New orchestration code that needs a query or a write adds a repository method rather than calling the model.

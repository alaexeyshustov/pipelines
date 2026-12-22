---
paths:
  - "app/repositories/**/*.rb"
  - "lib/orchestration/**/*.rb"
---

# Repositories (`app/repositories`) and orchestration

`lib/orchestration` reads and writes records only through `app/repositories`, the `persistence` layer (ADR 0020). ArchSpec (`orchestration_runtime`) and `App/NoActiveRecordInOrchestration` enforce it.

- A repository is a stateless module of `def self.` methods named after the model (`EmailRepository`, `Orchestration::ActionRunRepository`). It takes and returns records, arrays of records and ids, not relations.
- Orchestration may read associations of the records it holds and call finders the model defines; it never calls `where`, `pluck`, `update!`, `create!`, `save`, `transaction` and the like itself. Add a repository method instead.
- Several repository calls in one transaction: `ApplicationRepository.transaction { ... }`; `ApplicationRepository.rollback!` rolls back quietly. Rescue `ApplicationRepository::Error`, not an `ActiveRecord` error.
- `GoogleOauthTokenRepository` is the exception to "records in, records out": it is googleauth's token store for `lib/emails` (infra), so it returns the token JSON string and is injected from `config/initializers/emails.rb`.
- Repositories depend only on models (and `infra`), never on services, tools or orchestration.

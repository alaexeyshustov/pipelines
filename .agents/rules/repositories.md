---
paths:
  - "app/repositories/**/*.rb"
  - "lib/orchestration/**/*.rb"
---

# Repositories (`app/repositories`) and orchestration

`lib/orchestration` reads and writes records only through `app/repositories`, the `persistence` layer (ADR 0019). ArchSpec (`orchestration_runtime`) and `App/NoActiveRecordInOrchestration` enforce it.

- A repository is a stateless module of `def self.` methods named after the model (`EmailRepository`, `Orchestration::ActionRunRepository`). It takes and returns records, arrays of records and ids, not relations.
- Orchestration may read associations of the records it holds and call finders the model defines; it never calls `where`, `pluck`, `update!`, `create!`, `save`, `transaction` and the like itself. Add a repository method instead.
- Several repository calls in one transaction: `ApplicationRepository.transaction { ... }`; `ApplicationRepository.rollback!` rolls back quietly. Rescue `ApplicationRepository::Error`, not an `ActiveRecord` error.
- Repositories depend only on models (and `infra`), never on services, tools or orchestration.

---
paths:
  - "app/repositories/**/*.rb"
  - "lib/orchestration/**/*.rb"
---

# Repositories (`app/repositories`) and orchestration

- Name each repository module after its model (`EmailRepository`, `Orchestration::ActionRunRepository`).
- Orchestration may read associations on held records and call model-defined finders; add a repository method for any query or write.
- Wrap multi-call orchestration transactions in `ApplicationRepository.transaction { ... }` (`ApplicationRepository.rollback!` rolls back quietly) and rescue `ApplicationRepository::Error`.
- `GoogleOauthTokenRepository` is the exception: googleauth's token store for `lib/emails` (infra), returning the token JSON string; injected from `config/initializers/emails.rb`.

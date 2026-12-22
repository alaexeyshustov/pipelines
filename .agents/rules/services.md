---
paths:
  - "app/services/**/*.rb"
---

# Services (`app/services`)

- Fallible services add `:error` to `Result` and `include ServiceResult`:
  ```ruby
  Result = Data.define(:url, :error) { include ServiceResult }
  ```
  Rescue expected library errors at `call` (or build a domain error instance) and return the exception in `error` with other members `nil`. Private helpers return error values instead of raising.
- Callers check `result.error` / `failure?`; jobs re-raise it to trigger `retry_on`.
- Synchronous service-to-service calls are fine; async or multi-step flows belong in jobs or `lib/orchestration`. Most domain logic lives in `lib/`.

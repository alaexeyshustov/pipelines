---
paths:
  - "app/services/**/*.rb"
---

# Services (`app/services`)

Services never raise (ADR 0019, enforced by `App/NoRaiseInService`). A service that can fail returns a `Data.define` Result with an `error` member and `include ServiceResult`:

```ruby
Result = Data.define(:url, :error) { include ServiceResult }
```

- Rescue the library errors you expect at the `call` boundary and return the exception in `error`, with the other members nil. For an expected failure, build your own error class (`Unsupported.new(...)`) and return it; do not raise it.
- Private helpers return the error as a value (`String | Unsupported`) instead of raising it.
- Only a transaction rollback may raise: `raise ActiveRecord::Rollback`, or a raise inside a `transaction` block.
- Callers check `result.error` (or `failure?`). A job re-raises it to reach its `retry_on`.

Services may call other services for synchronous domain logic and propagate their results. Async or multi-step pipeline flows belong in a job or in orchestration (`lib/orchestration`).

Most domain logic lives in `lib/` (`lib/orchestration`, `lib/evaluation`); follow the style of the surrounding module there.

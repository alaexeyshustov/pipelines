---
paths:
  - "app/forms/**/*.rb"
---

# Form objects

- `#save` returns `true`/`false`, wraps multi-model writes in a transaction, and copies nested `RecordInvalid` errors onto the form's `errors`.

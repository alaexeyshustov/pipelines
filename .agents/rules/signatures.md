---
paths:
  - "sig/**/*.rbs"
---

# RBS signatures

- Hand-written (including AR column readers and gem DSL like `acts_as_chat`, AASM events, scopes); do not run `rbs_rails`.
- Shared AR/gem shims live in `sig/app/models/application_record.rbs` and `sig/shims/` — add or update a shim for missing gem types rather than skipping checks.
- Prefer inline literal hashes (`{ status: String }`) for known keys and named `type` aliases (`type foo_result = ...`) for shared or complex shapes.

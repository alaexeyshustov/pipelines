---
paths:
  - "sig/**/*.rbs"
---

# RBS signatures

- Mirror every Ruby source path under `sig/` and update `.rbs` whenever adding/renaming/deleting classes, methods, constants, or `@ivars`.
- Hand-written (including AR column readers and gem DSL like `acts_as_chat`, AASM events, scopes); `rbs_rails` is not run. Shared AR/gem shims live in `sig/app/models/application_record.rbs` and `sig/shims/`.
- Avoid `untyped`: prefer unions, optionals, generics, interfaces (`_Name`), inline literal hashes (`{ status: String }`), or named type aliases (`type foo_result = ...`).
- Side-effect-only methods return `void`, not `nil`. `void?` is invalid RBS syntax; use real nullable types (`String?`, `bool?`) aligned with Ruby call paths.
- Declare private helpers too. Steep checks `lib/`, `app/jobs`, `app/models`, `app/repositories`, `app/services`, and `app/tools` (`Steepfile` ignore list may only shrink).
- Missing gem types: add/update a shim in `sig/shims/` rather than skipping checks.
- Verify: `bundle exec rbs -r optparse validate`, `bundle exec steep check --jobs 2`, `bundle exec rigor check`.

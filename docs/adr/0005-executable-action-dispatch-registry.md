# ADR 0005: Explicit registry for executable action dispatch

## Status
Accepted.

## Context
Dispatching `Executable` service actions via `constantize` on a stored class-name string left the `.call` interface unenforced, coupled callers to class lookup, and forced specs to stub `constantize`.

## Decision
Register executors explicitly in `Orchestration::ServiceRegistry` and remove `constantize`. `ActionExecutor` dispatches through the registry; adding an executor is one class plus one registry entry.

## Consequences
- Stored action names cannot instantiate arbitrary constants.
- Test doubles satisfy `#call` directly without stubbing `constantize`.

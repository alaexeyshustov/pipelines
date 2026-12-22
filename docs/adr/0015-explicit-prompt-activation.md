# ADR 0015: Explicit prompt activation

## Status
Accepted (GH #301; amended by GH #182).

## Context
`Evaluation::ActivePromptResolver` previously served the newest `Evaluation::Prompt`, putting unreviewed drafts live immediately. The Activate button wrote a `metadata` JSON flag nothing read at runtime.

## Decision
- **Column + partial unique index:** `evaluation_prompts.active` (boolean, default `false`) with a partial unique index on `name WHERE active` enforces at most one live version per agent. `activated_at` is stamped on activation and never cleared ("was live before").
- **Runtime resolution:** Resolver returns the active version's `system_prompt`, or `nil` to fall back to `Orchestration::Agent#prompt` (reads the domain model, not `AgentCatalog`, respecting layer boundaries).
- **Guards & immutability:** `Prompt#activate!` swaps active flags transactionally without guards; callers enforce them (experiment Activate requires `experiment.completed?`; Prompts page requires `Prompt#activatable?` — `activated_at` present or completed experiment, allowing rollback without re-running). Prompts are immutable except `active`/`activated_at`.
- **`metadata.origin` stays plain JSON without `serialize :metadata, coder: JSON` (GH #182):** legacy/test rows can hold non-JSON strings that would cause `activate!` (`update!`) to raise under `serialize`; `origin` is write-once and never queried, so it is not a column.

## Consequences
- New/improved drafts stay inactive until explicitly activated.
- `LoadSamplesTool` wraps sample data in `<untrusted_sample>` tags (escaped, 4,000-char cap, max 20 samples).

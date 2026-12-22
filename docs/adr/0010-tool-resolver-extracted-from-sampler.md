# ADR 0010: Extract `Orchestration::ToolResolver` from `Evaluation::Sampler`

## Status
Accepted. Amended by GH #299 (registry lookup) and `6d745aea` (`Orchestration::SamplingGateway`).

## Context
`Evaluation::Sampler` originally validated tool namespaces and constantized stored tool names itself, duplicating orchestration security logic across three places.

## Decision
- `Orchestration::ToolResolver` (`lib/orchestration/tool_resolver.rb`) owns tool lookup and `.tools` fallback via `ToolResolver.lookup(name)` (`REGISTRY.fetch`, raising `ArgumentError, "Unknown tool class: ..."`), shared with `AgentResolutionPolicy` (GH #299). Stored tool names are never `constantize`d.
- `Orchestration::Agent` validates configured tools against `Agent.available_tools` (domain cannot depend on `lib/orchestration`); a spec pins `REGISTRY.keys == available_tools`.
- Caller-supplied `tool_classes:` bypass registry lookup so `Evaluation::Sampler` can pass anonymous write-blocked subclasses.
- **Amendment (`6d745aea`):** `Orchestration::SamplingGateway.build` wraps agent lookup, resolution, and `RuntimeAgentBuilder` behind a single orchestration seam for `Evaluation::Sampler#build_agent`, while write-tool blocking and `Evaluation::Sample` persistence stay in `Sampler`.

## Consequences
- Single source of truth for allowed LLM tools; no string `constantize` on stored names.
- Evaluation stays decoupled from orchestration internals via `SamplingGateway`.

## Essentials

- Be brief.
- Dependency rules live in [Archspec.rb](Archspec.rb); run `bundle exec archspec check`. Don't add to `archspec_todo.yml`.
- Check [.agents/rules/](.agents/rules/) for path-specific conventions (services, forms, repositories, specs, signatures). Many are enforced by custom cops in `lib/rubocop/cop/`.
- Ruby navigation: the `rubydex` MCP answers constant questions (`find_constant_references` for "who uses X", `get_descendants` for subclasses and includers); `bundle exec rdx query '<Cypher>'` (see `--schema`) answers structural ones. Grep for method calls, ERB render sites and `perform_later`: rubydex has no call graph. The MCP index is a startup snapshot; `rdx query` re-indexes each run.

## Definition of done

Local subset of CI (`.github/workflows/ci.yml`); RubyCritic and mutant stay in CI.

- `COVERAGE=true bundle exec rspec`
- `bundle exec rubocop` and `bundle exec archspec check --check-todo`
- `bundle exec rbs -r optparse validate`, `bundle exec steep check --jobs 2` (default workers can OOM sandbox), `bundle exec bin/rbs_audit coverage --threshold=90`
- `bundle exec rigor check` (setup in [Gotchas](docs/claude/gotchas.md#rigor-rigordistyml-rigor-baselineyml))
- `bundle exec herb analyze .`
- `bundle exec brakeman --no-pager` and `bundle exec bundle-audit check --update` (needs network)
- `for t in .sandbox/test/*_test.rb; do ruby "$t" || exit 1; done`
- JS/ERB changed: `pnpm lint`, `pnpm format:check`, `pnpm herb:lint`

## Role subagents (`.claude/agents/`)

Run in turn: `planner` → `architect` (cross-layer work) → `tester` (red specs) → `implementor` (green) → `tester` (coverage) → `critique`. `planner`, `architect`, and `critique` are read-only; `tester` edits only `spec/` and `.sandbox/test/`.

## Project context

- [ADRs](docs/adr/README.md) · [Glossary](CONTEXT.md) · [Architecture](docs/architecture.md) · [Schemas](docs/schemas.md)
- [Orchestration](docs/orchestration.md) · [Evaluations](docs/evals.md) · [Connectors](docs/connectors.md) · [Telemetry](docs/telemetry.md) · [Local models](docs/local_models.md)
- [Gotchas](docs/claude/gotchas.md)

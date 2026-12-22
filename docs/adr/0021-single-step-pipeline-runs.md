# ADR 0021: Single-step pipeline runs

## Status
Accepted (GH #179).

## Context
Pipelines could only execute end to end, forcing slow/paid upstream steps to re-run when debugging or re-running a single step.

## Decision
- **Reuse `PipelineRun`:** Nullable `target_step_id` (FK `restrict_with_error`) and `source_pipeline_run_id` (self-FK nullify); `PipelineRun.full` / `.single_step` distinguish scopes. `PipelineRunner#steps_to_run` runs only the target step; claim, heartbeat, resume, and mutual blocking with full runs ([ADR 0019](0019-resumable-pipeline-runs.md)) are unchanged.
- **Source chain outputs:** `PipelineRun#source_chain` walks sources oldest-to-newest (one recursive query); `Orchestration::UpstreamOutputs.for(run)` merges completed outputs in order so newer outputs override older ones and failed reruns never mask older outputs. Later steps copy `initial_input` from the chain root.
- **Startability:** The first enabled step is always startable (new chain); later steps require every step action of the previous enabled step to have a completed `ActionRun` in the latest run's chain (`Pipeline#startable_step_ids`). `PipelineRunForm` enforces startability, enabled state, and resolvable input mappings.
- **Scheduler & deletion:** `SchedulerJob` checks only `PipelineRun.full`. Non-running failed or single-step runs are deletable (`PipelineRun#deletable?`); deleting a source nullifies child links. `Pipeline` declares `has_many :pipeline_runs` before `:steps` so destroying a pipeline removes runs before steps.

## Consequences
- Startability is recomputed per page load; deleting a source run can make downstream steps non-startable.
- Only step 1 prompts for `initial_input`; if step 1 is disabled, the next enabled step is first for the form (which rejects missing required input if invoked without the dialog).

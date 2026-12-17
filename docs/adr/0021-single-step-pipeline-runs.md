# ADR 0021: Single-step pipeline runs

## Status
Accepted (GH #179)

## Context
A pipeline could only run end to end. Debugging or re-running one step meant re-running every step before it, including the slow and paid ones.

## Decision
- **A single-step run is a `PipelineRun`** with a nullable `target_step_id` (FK to `orchestration_steps`, restrict) and a nullable `source_pipeline_run_id` (self-FK, nullify). `triggered_by` stays `manual`. `PipelineRun.full` / `.single_step` split the two. `PipelineRunner#steps_to_run` runs the target step alone, else the enabled steps; the resume, claim and heartbeat logic of [ADR 0019](0019-resumable-pipeline-runs.md) is unchanged.
- **Upstream outputs come from a source chain.** A run's `source_run` is the run it continues; `PipelineRun#source_chain` lists the sources oldest to newest (one recursive query). `Orchestration::UpstreamOutputs.for(run)` merges the completed outputs of the chain in that order, so a newer output replaces an older one under the same output key. A failed rerun does not hide an older completed output.
- **Which step can start.** The first enabled step always can; it starts a new chain (no source run, the dialog supplies `initial_input`). Any other step can start only if every step action of the previous enabled step has a completed `ActionRun` in the chain of the latest run (`Pipeline#startable_step_ids`, asked once per page). `PipelineRunForm` refuses a step that cannot start ("Run step X first."), a disabled step, and a step whose input mappings cannot be resolved from the available outputs ("X needs output ..."). A later step copies `initial_input` from the root of the chain.
- **Blocking is unchanged.** A single-step run and a full run block each other, like two full runs. The scope is "this step only": the later steps are not run.
- **The scheduler ignores single-step runs.** `SchedulerJob` computes the last finish from `PipelineRun.full`, so a manual step run does not delay a due scheduled run.
- **Deleting runs.** A run that is not in progress and is not a completed full run (failed, or any single-step run) can be deleted from the history (`PipelineRun#deletable?`). Deleting a source run nullifies `source_pipeline_run_id` of the runs that point to it, which can make later steps not startable. A step that single-step runs target cannot be removed while they exist (`restrict_with_error`; the steps controller shows the error). `Pipeline` declares `pipeline_runs` before `steps`, so destroying a pipeline removes the runs first.

## Consequences
- The run history has a Scope column ("Full" or the step name); the run page shows the target step and a link to the source run, and marks the other steps "not in this run".
- A deleted or reset chain can disable later "Run this step" buttons; the state is recomputed on each page load, not stored.
- The first step is the only one that asks for the pipeline's initial input; a disabled first step makes the next enabled step the first one for the form but not for the dialog button (the button then runs without the dialog and the form refuses a missing required input).

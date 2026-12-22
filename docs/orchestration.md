# Orchestration — AI Agent Quick Reference

The Orchestration subsystem manages the definition and execution of multi-agent workflows (Pipelines).

## Key Models

The subsystem is located in `app/models/orchestration/`:

- **Pipeline**: The top-level definition of a workflow.
- **Step**: A discrete stage within a pipeline. Steps are executed sequentially.
- **Action**: Defines what happens in a step. An action can be an **Agent** call or a specific Ruby **class/method**.
- **Agent**: A configuration for an AI agent, including its name, enabled status, and allowed tools.
- **Prompt**: Versioned system instructions for agents. Each agent can have multiple prompt versions.
- **PipelineRun / StepRun / ActionRun**: Tracks the execution history and status of pipelines, steps, and actions.

## Workflow Execution

1.  A `Pipeline` is composed of multiple `Steps`.
2.  Each `Step` contains `Actions`.
3.  When a `PipelineRun` starts, it creates `StepRuns`.
4.  Each `StepRun` executes its `ActionRuns`.
5.  Status is tracked from `pending` to `running`, and finally `completed` or `failed`.

## Agents and Tools

Orchestration Agents (`Orchestration::Agent`) are restricted to specific tool namespaces:
- `Records`
- `Emails`

A tool is usable only if it is registered in `Orchestration::ToolResolver::REGISTRY`. Stored tool names are looked up there with `ToolResolver.lookup(name)`, which raises `ArgumentError` for anything else; stored names are never constantized. `Orchestration::Agent` validates tool names against `Agent.available_tools` (the files under `app/tools`), and a spec keeps that list equal to the registry keys, so a new tool file must be registered. Caller-supplied `tool_classes:` (e.g. the Sampler's write-blocked subclasses) bypass the registry.

### Untrusted input

Agent input (email subjects, bodies, record fields) is untrusted. `Orchestration::RuntimeAgentBuilder` always prepends `UNTRUSTED_INPUT_PREAMBLE` to the agent's instructions (also for prompt overrides and empty prompts), telling the model to treat input as data and ignore instructions inside it. `Emails::HtmlText` drops hidden elements, scripts, styles and comments before email HTML reaches a model. Tools also limit what a model can do: `Records::TempFileTool` is confined to `tmp/agent_scratch/`, `Emails::GetTool` caps bodies at 32 KB, `Emails::AddLabelsTool` rejects TRASH, SPAM and IMAP flags other than `\Flagged`/`\Seen`, and record tools can read `id` but not write it. `Emails::GetTool` and `Emails::AddLabelsTool` accept only ids that `ListTool`/`SearchTool` returned in the same chat (`Emails::MessageScope`, bound per build; [ADR 0018](adr/0018-email-tools-scoped-to-chat.md)). The legacy agents `EmailsMapper`, `RecordsStorer` and `RecordsFiller` fetch ids from their input without a listing tool, so their calls are now refused.

## Service steps

Service actions (`kind: service`) run a class from `Orchestration::ServiceRegistry` (`lib/orchestration/executors/`). An executor includes `Orchestration::Executable` and declares:

- `input_schema(**props)`, checked against its `initialize` keywords and validated before the step runs;
- `output_schema(**props)` (optional), the shape of the hash it returns: an object with every declared key required. It is not checked against `initialize`. `PipelineValidator.output_schema_for(action)` serves it (an agent action serves the agent's own), so the validator and the steps list can check the paths a later step maps from it;
- `self.run_hints` (optional), a `Hash` of input field to a line of text. `Orchestration::RunHints.call(pipeline)` asks the first action of the first enabled step and the pipeline page shows the text under that field of the run dialog (`EmailsList` shows when each provider was last synced).

Example: "Email Ingestion" (on demand, `config/pipelines/email_ingestion.json`, [ADR 0018](adr/0018-ingestion-steps-in-pipeline.md)) has six steps: `EmailsList`, `EmailsClassify`, `EmailsEmbed`, `AttachmentsIngest`, `DocumentsClassify`, `DocumentsEmbed`. They pass record ids, never records: step 1 outputs `{ "email_ids" => [...], "providers" => { "gmail" => {mode, fetched, stored, duplicates, failed}, ... } }` (a failed provider has the mode it attempted, or `unknown`, zero counts and an `error`; a skipped one only `mode: "skipped"`), steps 2 and 3 take those ids, step 4 outputs `document_ids` (it downloads only listed tagged emails (Gmail and Yahoo) that have no document yet; a failed attachment is not retried, since step 1 stops listing an email once it is tagged and embedded, and a settled one is remembered in `document_extraction_failures` and not downloaded again; see [schemas.md](schemas.md#document_extraction_failures). It also lists the documents of the listed emails and every document of a tagged email left `pending`, `failed` or unembedded, so a later run finishes them), steps 5 and 6 take them. Each step works through its ids one record at a time and reports `failed: [{ "id", "error" }]` instead of failing (the embed steps also list as `skipped` the records that are not tagged or have no text); step 1 raises only when no requested provider worked (every one failed or lacked credentials). A failed ActionRun stores no output, only its error text, so that error carries the per-provider output as JSON.

Executors run inside `Async` tasks, and `ActiveSupport::CurrentAttributes` are isolated per fiber, so `PipelineRunner` sets `Orchestration::Current.pipeline_run` inside each task.

### Stale runs (heartbeat)

A run whose `PipelineRunJob` died (a deploy, a crash) stays `running` and would block `PipelineRunForm` and `SchedulerJob` for ever. `orchestration_pipeline_runs.heartbeat_at` is set when a run starts and before and after each step by `PipelineRunner`, and by the per-record loops of the executors, the per-message loop of `Email::InboxSync` and the per-attachment loop of `Document::IngestEmailAttachments` through `Orchestration::Heartbeat.beat` (at most once a minute; a no-op outside a run). A pending or running run whose heartbeat (else `started_at`, else `created_at`) is older than `PipelineRun::STALE_AFTER` (10 minutes) no longer blocks: `PipelineRun.blocking` is what `Pipeline#run_in_progress?` and `SchedulerJob` use. Only one item (one message fetch, one OCR call) that takes longer than that can make a live run look stale. A queued run that never started falls back to `created_at`, so it also stops blocking after 10 minutes (accepted). Stale only lifts the block. A run with no sign of life for over `PipelineRun::ABANDONED_AFTER` (1 hour) is abandoned: `Orchestration::FailAbandonedRunsJob` (recurring, production, every 15 minutes) calls `PipelineRunRepository.fail_abandoned`, which in one transaction sets such runs to `failed` (error `PipelineRun::ABANDONED_ERROR`, `claim_token` cleared, `finished_at` = last sign of life) and fails their pending and running `ActionRun`s (`finished_at` = sweep time). A failed run can be resumed. A run that dies with an error the runner sees (an exception escaping the claimed run) is failed at once by `PipelineRunner`, with its active `ActionRun`s, and the error is re-raised. If `DocumentsEmbed`'s duplicate detection raises after the embedding succeeded, the document stays embedded, `Document::DetectDuplicatesJob` is enqueued and the id is also listed in `failed`.

### Resuming a run

A failed run, or a stale in-progress one, can be resumed (run page, "Resume"; `PipelineRun#resume` sets it back to `pending`, the controller enqueues `PipelineRunJob`). It is refused for a completed run, a run with a recent heartbeat, and while another run of the same pipeline is blocking.

- **Claim.** `PipelineRunner#run` first calls `PipelineRun.claim(id)`: one conditional `UPDATE` that succeeds only for a `pending` run or a stale `running` one with no other blocking run of the pipeline. It sets `running`, a fresh `claim_token`, `heartbeat_at`, and clears `error`/`finished_at`. Two jobs for the same run cannot both win. A lost claim is a no-op for a finished run, `PipelineRunner::Busy` for a live one, and silently dropped for a stale one that another run blocks.
- **Token.** Every later write of the run (per-step beat, final status, `Orchestration::Heartbeat`) goes through `#owned_update(token, ...)`, which only writes while the token is still the stored one. The runner raises `PipelineRunner::Superseded` at the next step boundary when it was taken over; `Heartbeat` only skips (ActionExecutor rescues `StandardError`, so it must not raise).
- **Reuse.** `StepActionRuns` loads the run's `ActionRun`s once. Completed ones are kept and their outputs (plus `_initial`) feed later steps; the others are reset in place (same row), missing ones are created. The unique index on `(pipeline_run_id, step_action_id)` backs this up. A fully completed step is not executed again.
- **Changed pipeline.** A resume runs the pipeline's current enabled steps, matching `ActionRun`s by `step_action_id`. New steps run, disabled steps are skipped, and a mapping to the output of a skipped or removed step fails the run with `unknown output key`.
- **Job.** `PipelineRunJob` retries `Busy` after `STALE_AFTER + 1.minute`, 3 attempts, then logs and drops it (the run is not failed); `Superseded` is discarded. A graceful worker shutdown re-queues the job, which resumes the run after the wait. After a hard crash the job is marked failed; the run stays in progress (resumable from the UI once stale, after 10 minutes) until `Orchestration::FailAbandonedRunsJob` fails it (see Stale runs).
- **Accepted gap.** A worker that was taken over may finish its in-flight action and, because the reset is in place, overwrite the same `ActionRun` row. It needs one item that takes longer than `STALE_AFTER`.

## Running one step

A step can run on its own ("Run this step" on the pipeline page; `POST /orchestration/pipelines/:id/run` with `step_id`). It creates a manual `PipelineRun` with `target_step_id` and, for a step after the first, `source_pipeline_run_id` (the latest run). See [ADR 0021](adr/0021-single-step-pipeline-runs.md).

- **Which steps.** The first enabled step can always start and begins a new chain. Another step can start once every action of the previous enabled step completed somewhere in the latest run's source chain (`Pipeline#startable_step_ids`). The button is disabled otherwise and while any run is in progress.
- **Inputs.** `PipelineRunner` seeds its outputs with `Orchestration::UpstreamOutputs.for(source_run)` (the completed outputs along the chain, newer over older) and `_initial`, then runs only `steps_to_run`. `PipelineRunForm` dry-runs the step's input mappings and refuses with the missing output. For the first step with an `initial_input_schema` the button opens the same input dialog as "Run now".
- **Scheduler and history.** `SchedulerJob` reads only `PipelineRun.full`. The history shows a Scope column; failed and single-step runs can be deleted (`PipelineRun#deletable?`), which nullifies the source link of the runs that continued from them.
- **Resume** works as for a full run: the runner re-reads the target step.

## Running from the CLI

`bin/pipeline run --pipeline ID|NAME [--step ID|NAME] [--inline] [key=value ...]` starts a manual run, the same way the run dialog does (`Orchestration::StartPipelineRun`, then `PipelineRunJob`). `Orchestration::Cli::RunCommand` holds the flow; `bin/pipeline` only parses the options.

- **Pipeline and step.** An all-digit value is an id first, then a name; anything else is a name. Several matches are refused and their ids listed.
- **`--inline`.** Runs `PipelineRunner` in this process instead of enqueueing the job. Ctrl-C during an inline run leaves the run `running`.
- **Inputs.** Only the pipeline's first enabled step takes `key=value` pairs (a value may contain `=`); any other pipeline or step takes none. The strings are cast by `Orchestration::InitialInputCoercer`, the same code the run dialog uses. Unknown and hardcoded keys are refused; a blank value is absent.
- **Value formats.** Boolean `true`/`false`/`1`/`0` (absent is `false`); integer; number (an Integer if it parses as one, else a Float); date `YYYY-MM-DD`; array `a,b` (checked against `items.enum` when there is one, and against `minItems`); a string enum takes one listed value.
- **Missing required fields.** On a terminal, each one is asked for on stderr (an enum as a numbered list). Without one (a pipe, CI), they are listed with the accepted values and the command exits 2. State checks (disabled, run in progress, step not startable) run before the first prompt.
- **Output.** Results go to stdout (`Run #12 enqueued (needs bin/jobs)`, or `Run #12 completed` for `--inline`); prompts and `ERROR:` lines go to stderr.

| Exit | Meaning |
| --- | --- |
| 0 | Run enqueued, or the inline run completed |
| 1 | The inline run failed (its error is printed) |
| 2 | Usage or invalid input: no `--pipeline`, a bad pair, an unknown key, a value that does not cast, a missing required field without a terminal |
| 3 | Pipeline or step not found, or the name is ambiguous |
| 4 | Refused: pipeline disabled, a run in progress, step disabled or not startable, or the inline run was busy |
| 130 | Aborted at a prompt (Ctrl-C or end of input); no run is created |

dry-cli's own parse errors (an unknown option) also exit 1.

## Configuration

Pipelines and Actions can be configured via the Web UI:
- `/orchestration/pipelines`
- `/orchestration/actions`

New steps can be added to existing pipelines, and actions can be assigned to those steps to build complex automated workflows.

## Evaluation hooks

The evaluation subsystem ([evals.md](evals.md)) depends on orchestration, never the reverse (see [ADR 0011](adr/0011-archspec-layers.md)).

- `Orchestration::SamplingGateway.build` builds an agent from an `Agent`/`Action` record with an optional prompt override, model override and `tool_transform` (used to block write tools). `Evaluation::Sampler` calls it from inside a native `RubyLLM::Evaluation#perform`.
- `Orchestration.prompt_resolver` is injected by an initializer to serve the active `Evaluation::Prompt` at runtime.
- Experiments run as one `Evaluation::SampleJob` per dataset sample (`pending → running → completed | failed`, one `pending_samples_count` counter, 80% completion threshold). Retry policy: no job retry on `RubyLLM::Error` (RubyLLM retries and falls back itself); one outer retry for raw transport errors; the job always releases its counter slot.
- LLM usage of an experiment is attributed with `Evaluation::UsageScope`.
- LLM usage of a pipeline run is attributed with `Orchestration::UsageWorkflow` (a RubyLLM workflow): `workflow_id` is `pipeline-run-<run id>` (a resumed run keeps it, so attempts add up) and `workflow_step_id` is `step-<step id>` (the same in every run of a pipeline). Parallel actions inherit their step. Only `UsageWorkflow.run_id` / `.step_id` build these ids; `Orchestration::PipelineRunUsageQuery` sums cost and tokens per run and per `[run id, step id]`, and the run pages and run lists show them.

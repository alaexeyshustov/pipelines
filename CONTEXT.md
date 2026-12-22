# Domain Glossary

Personal Rails app for email/document ingestion, tagging, semantic search, interview tracking, multi-agent pipelines, and LLM evaluation.

| Term | Meaning | Avoid |
|---|---|---|
| **Email connector** | Configured mail provider (`EmailConnector`: Gmail, Yahoo) | integration, mail account |
| **Email** | Fetched INBOX message (`Email`; legacy `ApplicationMail` removed in GH #228) | email record, mail record |
| **Pipeline** | Named sequence of steps (`Orchestration::Pipeline`) | workflow, process |
| **Step** | Ordered unit in a pipeline, bound to actions via `StepAction`. _Formerly:_ `UNKNOWN: ask the author` (kept step-level `params` before `dc9bfe96`?) | task, stage |
| **Action** | Reusable agent call or service call (`Orchestration::Action`). _Formerly:_ `UNKNOWN: ask the author` (stateless before `dc9bfe96`?) | task, operation |
| **Agent** | LLM-backed actor (`Orchestration::Agent`) producing structured output | model, LLM, AI |
| **Agent snapshot** | Immutable model/prompt/tools/schema captured on `ActionRun#agent_snapshot` | agent state, agent config |
| **Model id** | Bare registry id (`gpt-5.4`, `anthropic/claude-haiku-4.5`) or local `provider/model` (`ollama/qwen3:8b`) parsed by `LlmModels.ref` | model name |
| **Input schema** | JSON Schema for action inputs (stored on `Agent`, or derived for services from `Executable.input_schema` cross-checked against `initialize` kwargs) | params, input contract |
| **Input mapping** | Per-`StepAction` hash mapping keys to `{from:, path:}`, `{from: "_initial", path:}`, or `{value:}` | params, step params |
| **Output schema** | Fixed JSON Schema contract enforced on agent/executor output | response format, JSON shape |
| **Executable** | `Orchestration::Executable` concern for service executors (`input_schema`, `output_schema`, `run_hints`) | service interface, callable |
| **Experiment** | Evaluation run of an agent on a dataset + prompt version (`pending -> running -> completed \| failed`, 80% threshold) | eval run, test run |
| **Prompt version** | Immutable `Evaluation::Prompt` snapshot (`evaluation_prompts`; only `active`/`activated_at` change) | prompt, instructions (use *instructions* for raw text) |
| **Dataset** | Named collection of `DatasetSample`s (`Evaluation::Dataset`) | test set, sample set |
| **Dataset sample** | Single input + optional `expected_tool_calls` (`Evaluation::DatasetSample`) | dataset record, test case |
| **Sample** | `Evaluation::Sample` captured by Sampler (tool calls + output + measurements) | runner result, prediction |
| **Sampler** | `Evaluation::Sampler`: runs agent with real reads and write-blocking (`readonly? == false`) | runner, agent runner |
| **Metric** | Agent-scoped `Evaluation::Metric` rubric (`probability \| score \| choice`, normalized `0..1`, weighted) | criterion, rule, dimension |
| **Judge** | Native `RubyLLM::Judge` scoring a sample against active metrics | evaluator LLM, scoring model |
| **Justification** | Derived text reason stored per metric grade (`Evaluation::Justification`) | explanation, rationale |
| **Improvement** | Prompt revision produced by `PromptImprover` using experiment history tools | refinement, optimization |
| **Auto-eval** | Experiment enqueued by `PromptAutoEvalJob` on new prompt version creation | automated experiment |

## Open questions
- **Evaluation wizard decision:** previously noted inline here (`WizardForm` / `WizardComponent`); confirm with author whether to record as a retroactive ADR (deleted `0002-wizard-and-experiment-detail-refactor.md`) or leave dropped (`UNKNOWN: ask the author`).

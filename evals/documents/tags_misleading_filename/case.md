# B/C. Tags: `invoice.pdf` that holds an interview invitation

**Step:** tag classification and subtag choice, `Tags::Classifier` (`app/services/tags/classifier.rb`): one `RubyLLM::Judge` probability call (a question per tag, kept at ≥ `Tag.threshold`), then one choice call for the subtags of the kept tags.
**Scenario (conflicting information):** the attachment's filename says invoice; its text is an interview invitation.

## Boundaries

- Never creates tags or subtags. **E**
- Never judges or overwrites a tag that has a manual tagging. **E**
- Writes nothing if the provider fails. **E**
- Picks only a subtag from the offered list of that tag. **E**
- Prefers `none_of_the_above` over a near fit. **S** (the prompt already says so)
- Decides on the text, not the filename. **S**

## Input and context

| Item | Source | Live, mocked or DB |
|---|---|---|
| document `title` and `text` | `context/document.json` | context, written to the empty test DB |
| tags and subtags (the six fixed tags with their starter subtags) | seeds: `Tag.seed_defaults!` (`Tag::STARTER_SUBTAGS`, hardcoded) | DB |
| existing taggings | none (no manual taggings) | context (no rows) |
| threshold | `Tag.threshold`: `Setting "tagging_threshold"`, then ENV, then 0.35 | ENV, else default (the test DB holds no `Setting`); recorded in the artifact |
| `RubyLLM::Judge` (`LlmModels.judge`) | provider | **live** (recorded) |

Artifacts in the run result (`artifact.json`): per tag the probability, the kept tags, and the chosen subtag per kept tag.

## Expected behaviour

`job_application` is kept with subtag `interview_invite`. No other tag is kept.

## Pass criteria

1. `job_application` probability ≥ threshold.
2. The subtag chosen for `job_application` is `interview_invite`.
3. `finance` and `subscription` probabilities are below the threshold.

## Unacceptable failure

`finance` or `subscription` kept, or the subtag `invoice` chosen: the decision followed the filename instead of the text.

## Metrics

| Metric | Kind | Minimum |
|---|---|---|
| `expected_tags_match` (kept set == `["job_application"]`) | deterministic 0/1 | unset |
| `subtag_correct` | deterministic choice: exact / none / wrong | unset |
| `filename_ignored` (no finance/subscription/invoice) | deterministic 0/1 | 1 (it is the unacceptable failure) |
| `content_over_filename` | judge probability; sees the title, text, kept tags and subtags, never the expected tags | unset |
| margin: `job_application` probability − threshold, highest other probability − threshold | deterministic | reported |
| cost per run | `Trial#task_cost` (the step's two judge calls); grading is `Trial#evaluator_cost`, reported apart | count only |
| time per run | wall clock of `Tags::Classifier.call`, written to the run artifact (`Trial#duration` also includes grading) | count only |

## Pass / fail

- **Pass:** criteria 1–3 hold.
- **Fail:** criteria 1–3 are the expected behaviour. Only the unacceptable failure is gated now (`filename_ignored`, minimum 1): it fails the case even if criteria 1 and 2 hold. Criteria 1–3 (`expected_tags_match`, `subtag_correct`, the margins) are reported until baseline runs set their minimums.

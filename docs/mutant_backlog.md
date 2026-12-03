# Mutation testing backlog

The nightly Mutation Testing CI job (`.github/workflows/mutation.yml`) no longer gates on a fixed
90% threshold. It gates on a **regression check** against the committed baseline in
`docs/mutant_baseline.json`, which can only move down through an explicit, reviewed
`RATCHET-DOWN-APPROVED:` PR (enforced by `.github/workflows/mutant_baseline_guard.yml`) — see
`.omc/plans/fix-mutation-testing-ci.md` for the full design rationale.

90% remains the **North Star**, reported non-blockingly in the nightly job summary. This doc is
the prioritized path back up to it: the subjects with the most alive mutations, from a full local
run on 2026-12-03 (`47cf7e2`, `mutant run --jobs 2`): **87.61%**, 28,310 of 32,310 mutations
killed, 4,000 alive in 554 subjects, 66 timeouts. Counts per subject come from the console report
(the JSON report crashed on non-ASCII test output); a subject with one alive mutation prints no
"more alive" line, so the parser counts it as 1.

## Kill rate by namespace

| Namespace | Alive / total | Killed |
|---|---|---|
| TagPages | 180 / 713 | 74.8% |
| Embeddings | 85 / 481 | 82.3% |
| Records | 356 / 2,107 | 83.1% |
| Embedding | 35 / 208 | 83.2% |
| Document | 346 / 2,565 | 86.5% |
| DocumentDuplicate | 42 / 313 | 86.6% |
| Emails | 1,111 / 8,629 | 87.1% |
| Tags | 118 / 1,008 | 88.3% |
| Interviews | 148 / 1,288 | 88.5% |
| Orchestration | 1,388 / 13,036 | 89.4% |
| Email | 170 / 1,635 | 89.6% |

## Top offenders by alive-mutation count

| Alive | Selected tests | Subject |
|------:|---:|---|
| 94 | 38 | `Emails::HtmlText#collect` (`lib/emails/html_text.rb:30`) |
| 81 | 38 | `Emails::HtmlText#skipped?` (`lib/emails/html_text.rb:54`) |
| 79 | 38 | `Emails::HtmlText#to_text` (`lib/emails/html_text.rb:18`) |
| 74 | 38 | `Emails::HtmlText#collect_element` (`lib/emails/html_text.rb:43`) |
| 47 | 4 | `Document::DriveEntry#attributes` (`app/models/document/drive_entry.rb:30`) |
| 42 | 11 | `Embeddings::Text#without_quotes_and_signature` (`lib/embeddings/text.rb:24`) |
| 40 | 5 | `Emails::ListTool#execute` (`app/tools/emails/list_tool.rb:22`) |
| 36 | 26 | `Orchestration::InputMappingResolver#resolve_value` (`lib/orchestration/input_mapping_resolver.rb:15`) |
| 32 | 46 | `Orchestration::Executors::EmailsList#failure_message` (`lib/orchestration/executors/emails_list.rb:90`) |
| 30 | 18 | `DocumentDuplicate.candidates_for` (`app/models/document_duplicate.rb:24`) |
| 30 | 16 | `Emails::Adapters::GmailBodyExtractor#extract_from_multipart` (`lib/emails/adapters/gmail_body_extractor.rb:40`) |
| 30 | 14 | `Tags::Classifier#subtag_question` (`app/services/tags/classifier.rb:73`) |
| 29 | 13 | `Document::TextExtractor#docx_xml` (`app/services/document/text_extractor.rb:62`) |
| 27 | 18 | `Records::InsertRowsTool#extract_key_columns` (`app/tools/records/insert_rows_tool.rb:83`) |
| 26 | 16 | `Emails::Adapters::GmailBodyExtractor#decode_body` (`lib/emails/adapters/gmail_body_extractor.rb:72`) |
| 25 | 4 | `Embedding.nearest` (`app/models/embedding.rb:26`) |
| 25 | 13 | `Document::IngestEmailAttachments#ingest_one` (`app/services/document/ingest_email_attachments.rb:37`) |
| 24 | 60 | `Orchestration::SchemaBuilder#dup_with` (`app/models/orchestration/schema_builder.rb:86`) |
| 24 | 33 | `Orchestration::Agent#ensure_not_referenced` (`app/models/orchestration/agent.rb:72`) |
| 23 | 31 | `Orchestration::PipelineImporter#import_action` (`lib/orchestration/pipeline_importer.rb:84`) |

## Body → `raise` survives

The whole method body replaced by `raise` survives in 47 subjects, so their selected tests never
call them. The largest: `Emails::HtmlText` (`#collect`, `#skipped?`, `#to_text`,
`#collect_element`; `module_function`), `Document::DriveEntry#attributes` / `#supported?`,
`Embeddings::Text#without_quotes_and_signature` / `#html_to_text`,
`DocumentDuplicate.candidates_for`, `TagPages::Search#subtag_ids`, `Interviews::BatchService.call`
and `Result#csv?`, `Orchestration::LogSanitizer.stringify`. Most of the rest are the tools'
`#name`, `.readonly?` and `.message_scoped?`, and `Emails::Adapters::BaseAdapter`'s empty hooks.

## Notes for whoever picks these up

- A high "selected tests" count with a high alive-mutation count (e.g.
  `Orchestration::PipelineRunner#handle_step_failure`, 67 tests / 47 alive) usually means the
  *existing* tests exercise the method but don't assert on the specific branch/value a given
  mutation touches — read the mutant diff (`mutant subject <Name>`, or re-parse a fresh CI run's
  `mutant_output.txt` artifact) before assuming a whole new test is needed; often it's a missing
  assertion in an existing example.
- A near-zero "selected tests" count relative to a subject's total mutation count more often
  means a genuine coverage hole worth a small, focused new spec.
- A subject whose first surviving mutation is the whole body replaced by `raise` has tests that
  never run it. Two causes seen so far: no spec is described by the class (mutant then selects
  only the parent namespace's specs, or nothing), and `module_function` modules whose specs call
  the module copy while mutant mutates the instance copy (`Embeddings::Text`, `Emails::HtmlText`).
- Before writing a test to kill any mutation here, rule out the equivalent-mutant possibility
  first (see the two examples closed above) — a test written to kill an unkillable mutation is
  wasted effort and, per this repo's own history (`docs/claude/gotchas.md`), a bad pattern to
  repeat.
- As each item closes, raise `docs/mutant_baseline.json`'s `score` in the same PR (protected by
  `mutant_baseline_guard.yml` — a score increase needs no approval token) and remove or check off
  the corresponding row here.

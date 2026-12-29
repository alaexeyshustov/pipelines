---
paths:
  - "spec/**/*.rb"
---

# Specs

- Factories: explicit attributes (`create(:interview, status: :screening)`), traits for variants, `let` by default (`let!` only when the record must exist up front).
- System specs drive the verified interaction through the UI (`click_link`, `fill_in`, `accept_confirm`).
- Layout: `spec/lib/` for `lib/`, `spec/services/` for `app/services/`, `spec/requests/` for single actions, `spec/system/` for multi-step UI flows, `spec/components/` for components.
- N+1 queries fail specs via Prosopite (`spec/support/prosopite.rb`): fix them, or allowlist a method-scoped pattern there with a one-line reason.
- LLM chats: script replies with `stub_replies "Done"` / `stub_replies tool_call(:read_rows, table: "emails"), "Done", cost: 0.01` (`spec/support/ruby_llm.rb`), not `stub_request` or VCR on chat endpoints. Check what was sent with `sent_texts` / `asked_chats.sole.schema`, not request bodies. WebMock stays for embeddings, OCR, the Judge, and examples about wire behaviour (registry pricing, transport retries, HTTP spans).

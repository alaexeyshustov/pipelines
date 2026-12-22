# ADR 0016: Content Security Policy

## Status
Accepted (GH #312).

## Context
The CSP initializer was commented out, leaving no restriction on script sources or inline JS/handlers.

## Decision
- **Enforced everywhere (including test):** `default-src 'self'`, `object-src 'none'`, `base-uri 'self'`, `frame-ancestors 'none'`, `img-src`/`font-src 'self' data:`, `connect-src 'self'`.
- **Per-request script nonce:** `script-src 'self'` with fresh `SecureRandom.base64(16)` (`nonce_directives = %w[script-src]`), never derived from session id.
- **Styles keep `'unsafe-inline'` temporarily:** Turbo progress bar, tom-select, ApexCharts, and chart.js inject inline styles.
- **Per-engine `/monitoring` exception:** `RubyLLM::Monitoring::ApplicationController` allows `https://ga.jspm.io` in `config/initializers/ruby_llm_monitoring.rb` (never added globally). `/jobs` needs no exception (importmap-rails applies the nonce).
- **No `form-action`:** browsers apply `form-action` to redirects, which would break the Gmail OAuth POST redirect to Google.
- **No inline `<script>` / `on*=` / `style=`:** Turbo Drive retains the initial page nonce across frames/streams so fresh inline scripts would be blocked; `.herb.yml` enforces `html-require-script-nonce`, `html-no-event-handler-attributes`, `html-no-inline-script-elements`.

## Consequences
- New inline scripts or handlers fail `pnpm herb:lint` and `spec/system/csp/` (set `CSP_NETWORK_SPECS=1` for `/monitoring` check).
- Inline styles remain a gap until `'unsafe-inline'` is removed.

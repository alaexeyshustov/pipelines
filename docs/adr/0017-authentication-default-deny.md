# ADR 0017: Authentication, default deny

## Status
Accepted (GH #255).

## Context
Only `/jobs` had optional basic auth; public deployment requires default-deny auth across the app and both mounted engines (`/jobs`, `/monitoring`) for a single operator.

## Decision
- **Default deny:** `ApplicationController` includes `Authentication` (`before_action :require_authentication`). Only `sessions#new`/`#create` opt out (`allow_unauthenticated_access`); `/up` (`Rails::HealthController`) stays open. `spec/requests/route_authentication_spec.rb` fails if any route or mounted engine is reachable signed out.
- **Single operator:** `User` (`has_secure_password`) + `Session` (signed permanent `session_id` cookie), provisioned/reset via idempotent `bin/rails users:upsert` (`ADMIN_EMAIL`/`ADMIN_PASSWORD`); no sign-up or mailers.
- **Engines share the concern (no route constraint):** Mission Control inherits `::ApplicationController` (basic auth disabled); `RubyLLM::Monitoring::ApplicationController` includes `Authentication` in `to_prepare`. Route constraints were rejected because they return 404 instead of redirecting to login. Concern builds URLs with `main_app.` for isolated engines.
- **Turbo native routes disabled** (`config.turbo.draw_routes = false`): they mount on `ActionController::Base` outside auth.
- **Return-to & brute force:** `return_to` saves only signed-out HTML `GET` outside Turbo frames (prevents POST replay or frame polls overwriting the target). `sessions#create` rate-limits `10 / 3.minutes` via controller cache store.
- **Gmail OAuth compatibility:** `session_id` cookie uses `same_site: :lax` (not `:strict`, which drops cookies on cross-site Google callback) and login skips `reset_session` so `session[:gmail_oauth]` survives mid-flow login (safe because auth relies on the signed `session_id` cookie, not Rails session).
- **Host allowlist:** Production restricts `Host` to `APP_HOST` when set (`/up` excluded; optional at boot for `assets:precompile`).

## Consequences
- Request/system specs sign in by default (`:signed_out` opts out).
- Sessions have no expiry; multi-user management is out of scope.
- Any newly mounted engine must include `Authentication` or fail the route walk spec.

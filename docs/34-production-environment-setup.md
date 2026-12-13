# Production Environment Setup and Deployment Preparation

**Status: BLOCKED.** This document prepares configuration only. No production service was changed, no migration was applied to a hosted database, and no deployment was performed. Evidence checked on 2026-12-11.

## Repository and Task Evidence

The `TASK/Task04` through `TASK/Task07` files are requirement prompts, not completion records. Completion below is judged from current implementation, tests, and existing reports.

| Task | Status | Evidence and remaining gap |
| --- | --- | --- |
| 04 — Database schema and migrations | PARTIALLY READY | Nineteen ordered migrations exist and all are applied to the local `finance-tracker` database. Local financial-integrity SQL passes. Production schema/version/history are unknown. |
| 05 — RLS and database security | PARTIALLY READY | RLS policies and restricted RPCs exist; local cross-user/workspace SQL tests pass. No hosted RLS test or production schema review. |
| 06 — Authentication | BLOCKED pending policy reconciliation | Current web flow is passwordless Supabase email OTP. `TASK/Task06` specifies email/password login and recovery; this is not the current implementation. Hosted delivery and lifecycle tests are missing. |
| 07 — Onboarding/security audit | BLOCKED pending policy reconciliation | `TASK/Task07` requires Telegram-only account creation and prohibits website registration. The current app has `/register` email OTP and optional Telegram pairing. The prompt and implementation conflict. |

The security reports [docs/28](28-system-testing-and-security-audit.md) and [docs/29](29-complete-system-audit-and-production-readiness.md) are available and conclude **NOT READY**. They predate current code: for example, they report HMAC/replay controls incomplete, while current bot routes implement HMAC, timestamp checks, and nonce consumption with local tests. Hosted Auth, email, deployment, live bot, and production end-to-end gates remain unverified. These reports do not constitute a current production sign-off.

## Infrastructure Identification

| Service | Evidence | Status |
| --- | --- | --- |
| Vercel project | No `vercel.json`, local Vercel CLI, or confirmed project configuration found. | NOT VERIFIED; owner must identify the project. |
| Production domain | No approved domain or DNS configuration found. | NOT VERIFIED; owner must provide the canonical domain and DNS authority. |
| Supabase project | Read-only CLI inventory returned two projects, neither identified as Spud Finance Tracker. Local `project_id = "finance-tracker"` is only a local CLI label. | BLOCKED; owner must confirm the exact project ref and URL. Do not select either candidate by inference. |
| Telegram runtime/host | Python bot runs long polling through Docker Compose; Compose is a local container definition, not a production host. Separate tgcloud runtime uses webhooks but lacks the Python finance command set. | BLOCKED; owner must select runtime and host. Never run polling and webhook delivery concurrently for one bot token. |

No production URL, project ref, token, or secret is recorded here.

## Vercel Environment Variables

Set scopes separately. `Development` must point to a local or dedicated development Supabase project, `Preview` to a non-production project and test credentials, and `Production` only to the owner-confirmed production project. Never copy production secrets into Preview or Development.

| Variable | Consumer and purpose | Requiredness | Development | Preview | Production |
| --- | --- | --- | --- | --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | Web browser/server Supabase endpoint. | Required for web runtime startup. | Local/dev URL. | Dev/test project URL. | Confirmed production URL. |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Public Supabase key used with the user's authenticated session. Preferred public key. | Required unless the legacy anon key is supplied. | Matching dev key. | Matching non-prod key. | Matching production key. |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Legacy public key fallback. Publishable key wins if both are set. | Optional compatibility fallback. | Only if no publishable key. | Only if no publishable key. | Only if no publishable key. |
| `NEXT_PUBLIC_APP_URL` | Canonical app origin used for Auth email-change redirects; public value. | Optional in code; recommended/expected as the canonical production origin. | Local origin or unset. | Exact Preview origin or unset to use current origin. | Approved HTTPS production origin. |
| `SUPABASE_SECRET_KEY` | `server-only` admin client for restricted signed-bot RPC operations. Not used for normal user requests. | Required only when enabling those privileged bot routes. | Dev key only if testing bot routes. | Non-prod key only if testing bot routes. | Production key only after project confirmation and bot approval. |
| `SUPABASE_SERVICE_ROLE_KEY` | Legacy server-only fallback if `SUPABASE_SECRET_KEY` is absent. | Optional legacy compatibility; do not set alongside the modern key unless migration needs it. | Legacy dev key only if needed. | Legacy non-prod key only if needed. | Legacy production key only if already in use and explicitly approved. |
| `TELEGRAM_BOT_TOKEN` | Server-only Vercel secret used to verify Telegram Mini App initData before recording the Supabase Telegram identity link. | Required for Serverless account linking; never `NEXT_PUBLIC_*`. | Dedicated development bot token. | Separate test bot token. | Approved token shared with the selected Serverless bot, stored as a Vercel secret. |
| `BOT_INTERNAL_API_SECRET` | HMAC authentication between Python bot and Next.js bot API. Must match byte-for-byte within each environment. | Required for signed bot requests; current code requires at least 32 characters. | Dedicated dev value. | Separate test value shared by Preview and test bot. | Production value shared only with the selected production bot. |

`NEXT_PUBLIC_*` values are intentionally browser-visible and are not secrets. Never rename a private key to a `NEXT_PUBLIC_*` variable. The admin client prefers `SUPABASE_SECRET_KEY`, then supports `SUPABASE_SERVICE_ROLE_KEY` as an explicit legacy fallback. Both must belong to the same Supabase project as the URL. The admin client does not replace authenticated sessions, HMAC verification, or workspace/identity checks inside RPCs.

`APP_URL` is not consumed by current web code; use `NEXT_PUBLIC_APP_URL` instead. Do not configure unused aliases unless a reviewed compatibility need exists.

## Telegram Runtime Variables

These names are read by `apps/bot/src/finance_tracker_bot/config.py` for the Python polling bot. Keep them on the selected bot host, not in browser code or Vercel unless specifically noted.

| Variable | Requiredness | Use |
| --- | --- | --- |
| `TELEGRAM_BOT_TOKEN` | Required by the selected Telegram runtime; also configured server-only in Vercel for initData identity verification. | Secret in the Telegram runtime and Vercel; never commit or print it. |
| `BACKEND_API_BASE_URL` | Required. | HTTPS origin of the matching web backend; no API path suffix. |
| `BOT_INTERNAL_API_SECRET` | Required; minimum 32 characters. | Must match the Vercel server value for that environment. Equality has not been verified because no Vercel environment is identified. |
| `BOT_ENVIRONMENT` | Optional; defaults to `development`. | Accepted by settings; currently does not select runtime behavior. Set explicitly for operations, but do not assume it changes security controls. |
| `LOG_LEVEL` | Optional; defaults to `INFO`. | Python logging configuration. |
| `REQUEST_TIMEOUT_SECONDS` | Optional; defaults to `10`, must be positive. | Backend HTTP client timeout. |

The current finance-capable Python bot uses long polling. `docker-compose.yml` runs the container but identifies no managed production host or uptime service. `apps/telegram-serverless` uses a webhook runtime and separate static public config; it currently handles start/registration/session functions, not the complete finance command set. Do not use the same Bot API token with both update modes. Use a dedicated test bot for runtime cutover and stop the old mode before enabling another.

An ignored `apps/bot/.env` exists locally but was not read. No production/Vercel value is available for a safe HMAC equality check; report this as NOT VERIFIED.

## Supabase Auth and SMTP

Local `supabase/config.toml` is development configuration: Site URL and allowed callback use `http://localhost:3000`; email confirmations are enabled; OTP length is eight digits; local OTP lifetime is one hour; email resend frequency is 60 seconds. SMTP is commented out. These values do not prove hosted configuration.

For the confirmed production project, the owner must configure and test:

- Auth Site URL as the approved canonical HTTPS origin.
- Exact allowed callback URL `<origin>/auth/callback`; no broad wildcard redirects.
- Email OTP/confirmation template that renders `{{ .Token }}` and matches the passwordless OTP product decision.
- Production SMTP sender/domain, delivery monitoring, and rate limits.
- New-user registration, existing-user login, expiry, resend, session refresh, logout, and account-recovery or recovery policy, using a dedicated test account.

No SMTP provider, domain verification, hosted redirect, or real delivery test is present. If the owner retains the original Task 06 email/password requirement, the current OTP-only UX is a blocking product mismatch. If Telegram-only registration from Task 07 remains policy, web `/register` must be explicitly resolved before public launch; this document does not change it.

## Migrations and Data Recovery

The local ledger reports all 19 migrations applied locally. Production migration history is unknown; therefore the number of pending production migrations is unknown. The following is the ordered repository set, not a claim that it should be pushed wholesale:

1. `20261201000100_identity_workspaces_and_audit.sql`
2. `20261201000200_financial_accounts_transactions_and_ledger.sql`
3. `20261201000300_financial_integrity_and_rls.sql`
4. `20261201000400_rls_grants_and_authorized_operations.sql`
5. `20261201000500_telegram_only_account_provisioning.sql`
6. `20261201000600_profile_settings_and_onboarding.sql`
7. `20261201000700_telegram_identity_pairing.sql`
8. `20261201000800_financial_read_operations.sql`
9. `20261201000900_account_operations.sql`
10. `20261201001000_telegram_bot_operations.sql`
11. `20261201001100_email_signup_profiles.sql`
12. `20261211000100_profile_display_name.sql`
13. `20261211000200_telegram_transaction_categories_and_dates.sql`
14. `20261211000300_debt_credit_management.sql`
15. `20261211000400_debt_credit_account_guards.sql`
16. `20261211000500_debt_credit_history_listing.sql`
17. `20261211000600_bot_financial_reports.sql`
18. `20261211000700_financial_report_exact_totals.sql`
19. `20261211000800_authenticated_web_financial_reports.sql`

A source scan found no `DROP TABLE`, `DROP COLUMN`, or `TRUNCATE` statements. It did find policy, constraint, and function replacement operations (notably migrations `20261201000400`, `20261201000500`, and `20261211000200`) and data backfill/update work. Review each against the actual remote schema and data before any apply; local replay does not establish production compatibility. The expired bot-nonce cleanup is runtime function behavior, not a migration-time database reset.

Before the first production migration, require a verified backup/export or suitable PITR window, documented recovery owner, and restore rehearsal in a separate environment. Compare `migration list --remote` and a dry run only after the owner confirms the exact project ref. Preserve existing financial records. Prefer reviewed forward-fix migrations; a Vercel rollback does not roll back schema or restore database data. Never use `db reset` against production.

## Local Verification Evidence

Run on 2026-12-11 against this checkout:

| Check | Result |
| --- | --- |
| Web lint | PASS |
| TypeScript typecheck | PASS |
| Next.js production build | PASS |
| Task 08.1 env and server-only boundary tests | PASS, 7 tests |
| Telegram Serverless unit tests | PASS, 32 tests |
| Python bot tests | PASS, 38 tests, isolated local venv |
| Supabase SQL suites | PASS, 5 suites against local container `supabase_db_finance-tracker`, all fixtures roll back |
| `git diff --check` | PASS |
| Hosted Vercel/Supabase/SMTP/Telegram flows | NOT VERIFIED |

`docs/28` and `docs/29` contain earlier local results and a NOT READY conclusion. They should not be read as hosted production evidence. Current tests update some findings but do not lift the hosted blockers.

## Owner Decisions and Deployment Gates

Do not deploy until the owner provides/approves all of the following:

1. The authoritative account policy: web passwordless OTP registration, email/password, or Telegram-only creation. Resolve the conflicting Task 06/07 prompts against the current app before enabling public onboarding.
2. Exact Vercel project, repository/root-directory settings, hosting plan, approved canonical domain, and DNS owner.
3. Exact production Supabase project ref/URL, region, PostgreSQL version, environment separation, migration history, and confirmation no other project is the target.
4. Approved bot runtime and host. For the Python bot, arrange always-on polling host, secure secret storage, monitoring, and rollback. Use a separate test token; do not start a webhook runtime with the same token.
5. Production SMTP ownership/configuration and Auth redirect approval.
6. Backup/PITR plan, restore rehearsal, deployment rollback owner, and forward-fix procedure.
7. Dedicated non-production identities and permission to perform test financial operations only in that non-production environment.

**Current deployment decision: BLOCKED.** Recommended next step: owner confirms items 1–3 first; then provision/identify a dedicated development Supabase project and a separate Vercel Preview environment. Do not configure Production or apply migrations until that non-production release path, backup plan, and live tests pass.

# Telegram Serverless Feature-Parity Checklist

**Baseline audited:** 2026-12-11. This checklist was written before implementation for Task 08.3. It compares current code, not planned behavior. It does not claim live Telegram or hosted Supabase verification.

## Existing Python Bot

| Capability | Current evidence |
| --- | --- |
| `/start`, `/help`, `/login`, `/settings` | Implemented in `apps/bot/src/finance_tracker_bot/routers/health.py`; OTP login automatically associates the verified Telegram ID with the Supabase Auth user. |
| `/income`, `/expense` | Multi-step amount, dynamic categories, optional description, local-date input, confirmation/cancel, 20-minute FSM draft expiry. |
| `/cancel` | Clears active transaction and debt/credit FSM operation. |
| `/debt`, `/credit` | Create/list/details/history; debt repayment and credit collection; principal, interest, fees, dates, confirmation, idempotency IDs. |
| `/today`, `/l7`, `/l30` | Uses the HMAC-protected, paginated activity RPC and workspace timezone; displays all activity oldest-first, with summaries after the rows. |
| `/month` | Interactive month/format flow; sends an in-memory PDF or genuine `.xlsx` with a complete transaction worksheet and per-currency summary. |
| Backend authorization | HMAC-SHA256 with timestamp, UUID nonce, method/path/query/body hash; nonce consumed in Supabase; server-only secret and service client. |
| State and update mode | aiogram long polling; FSM currently uses in-memory storage, so drafts do not survive process restarts. |
| User identity | Telegram numeric ID is sent to Vercel; database RPCs resolve active Telegram account and workspace. |

## Existing Telegram Serverless Bot

| Capability | Current evidence |
| --- | --- |
| `/start` | Welcome/help text only. |
| `/register` | Opens Mini App; signup OTP request/verify/resend exists. User enters OTP in Mini App, not chat. |
| `/login` | Currently same signup entry; there is no separate `create_user: false` login mode. |
| `/logout` | Explicitly disabled; no persistent session is stored. |
| `/cancel` | Clears pending registration only; no financial draft support. |
| Financial commands/reports | Missing: `/income`, `/expense`, `/debt`, `/credit`, `/today`, `/l7`, `/l30`. |
| Identity/session state | `telegram_identity_links` and pending registrations are stored in tgcloud SQLite. Successful OTP currently calls `ensure_authenticated_profile`, then immediately signs out. No session table is declared; `session.js` endpoint returns `persistent_session_disabled`. |
| Runtime and persistence | Telegram-managed webhooks, isolated V8 invocations, persistent per-bot SQLite/kv; arbitrary npm packages, Node filesystem, and Node crypto are unavailable. |

## Backend and Security Contract

- Vercel internal bot APIs currently require the shared HMAC secret. Their existing HMAC/time/nonce controls and service-role boundary must remain unchanged for the Python reference runtime.
- The official tgcloud runtime documentation describes only `sdk`, project modules, and `sdk/fetch` at runtime. It does not document application environment secrets. `TGCLOUD_TOKEN` is a CLI deployment credential, not an application secret. Therefore the Python shared HMAC secret must not be copied into deployed tgcloud source or public config.
- The implemented Serverless path is a verified Supabase user session calling existing user-scoped Vercel APIs. The web APIs verify the bearer token with Supabase Auth and query with a publishable-key client carrying that user JWT; they never accept a service-role key from tgcloud.
- The tgcloud runtime has no documented app-secret/environment-variable interface, so it cannot safely receive `BOT_INTERNAL_API_SECRET`. Serverless financial calls therefore do not use the Python gateway's shared-secret HMAC. That gateway's HMAC/time/nonce implementation remains unchanged for Python. Telegram identity linking uses Telegram's signed Mini App initData, validated in Vercel with server-only `TELEGRAM_BOT_TOKEN`, plus the authenticated Supabase session. Owner confirmation is still required that this user-session API boundary is accepted for Serverless; do not copy the shared HMAC secret into tgcloud code.
- Telegram identity in handlers comes from Telegram's delivered update. Mini App endpoints receive platform-verified `ctx.initData`. Neither a username nor a user ID supplied by ordinary chat text is authorization.
- tgcloud SQLite/kv may hold only OTP pending state, the Telegram-to-Supabase session association, refreshable Auth session material, draft state, and update-deduplication metadata. No financial record, balance, category, or ledger data is authoritative or stored there.
- Supabase Auth remains the identity authority and Supabase PostgreSQL remains the financial source of truth. Persistent refresh-token storage in Telegram's database has no documented app-level at-rest encryption guarantee in the reviewed docs; this remains a deployment security gate.

## Implementation Acceptance Checklist

- [x] Distinguish signup (`create_user: true`) from login (`create_user: false`) in the same OTP Mini App; generic anti-enumeration feedback; OTP never in chat.
- [x] Store and refresh the verified Supabase session against the Telegram ID; reject mismatched identity refreshes; revoke/delete the session on `/logout`.
- [x] Persist temporary conversational drafts in KV with a bounded expiry; `/cancel` clears them; writes use stable IDs and database idempotency.
- [x] Use authenticated user-scoped Vercel APIs for dynamic account/category context, transaction writes, debt/credit operations, and report reads.
- [x] Implement `/income` and `/expense` with exact minor-unit parsing, dynamic categories, optional descriptions, workspace-local dates, confirmation, cancellation, expiry.
- [x] Implement `/debt` and `/credit` create/list/history/settle flows; principal and interest/fees follow existing database RPC accounting rules.
- [x] Implement `/today`, `/l7`, and `/l30` through the existing report route and database report function.
- [x] Deduplicate Telegram update IDs with atomic KV claims; writes reuse a persisted idempotency UUID after retry.
- [x] Keep the Python bot intact; no production webhook or tgcloud deploy was activated.
- [ ] Verify Telegram Serverless database/session-token at-rest controls and approve before production use.
- [ ] Confirm Vercel origin, `TELEGRAM_BOT_TOKEN` secret, Supabase project, and the user-session integration decision in a non-production environment.

## Migration and Deployment Gates

- No Supabase PostgreSQL migration was added or applied.
- The tgcloud SQLite schema has two additive changes: `telegram_pending_registrations.mode` with a `register` default, and the `telegram_auth_sessions` table for rotating Supabase sessions. They require a reviewed `tgcloud migrate` against a dedicated test bot before Serverless login can work. No tgcloud migration was executed in this task.
- SQLite/KV stores only OTP-pending metadata, the Telegram-to-Supabase session association, bearer session tokens, short-lived financial drafts, and webhook dedupe markers. Canonical identities and all financial records remain in Supabase.
- The shared Python `BOT_INTERNAL_API_SECRET` is not present in the tgcloud runtime. Serverless calls use a verified user JWT and RLS-backed APIs; Python's existing HMAC gateway remains unchanged. If policy requires the same shared-secret HMAC protocol for Serverless, deployment remains blocked until Telegram documents an app-secret mechanism or the owner approves a different server-auth contract.
- Production session-token storage remains blocked pending owner approval of Telegram's at-rest storage/access guarantees. Hosted Auth, SMTP, Vercel, live tgcloud execution, webhook, and cross-platform behavior were not tested.

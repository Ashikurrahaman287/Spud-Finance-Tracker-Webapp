# Development Roadmap: 25 Tasks

This is the approved initial roadmap. The excluded Advanced Financial Features phase is intentionally absent. Investment, advanced budgeting, and savings-goal work is not implied by any task below.

## Tasks and Dependencies

| # | Task | Depends on | Completion gate |
| ---: | --- | --- | --- |
| 1 | Confirm product boundaries, roles, and acceptance criteria | None | Scope and exclusions accepted; unresolved legal/operational decisions assigned. |
| 2 | Approve architecture, tenant model, financial rules, and security decisions | 1 | Architecture documents reviewed; no contradictory data/auth rules. |
| 3 | Initialize monorepo, web, bot, contracts, Docker, and local docs | 2 | Clean install, build/lint/typecheck, Python validation, container build where available. |
| 4 | Add CI checks and dependency update policy | 3 | Pull requests run deterministic format/lint/type/build and dependency checks. |
| 5 | Configure Supabase CLI project and migration workflow | 2, 3 | Local/test project workflow is repeatable; no production mutation. |
| 6 | Create identity profile, user settings, and workspace schema | 5 | Auth identity mapping and workspace onboarding schema reviewed. |
| 7 | Implement RLS helpers, workspace policies, and cross-tenant tests | 6 | Positive and negative access tests pass across two users/workspaces. |
| 8 | Implement web registration, sign-in, session refresh, and recovery | 3, 6, 7 | Email auth/recovery works; protected routes deny anonymous users. |
| 9 | Build onboarding and private default workspace creation | 6, 7, 8 | Idempotent onboarding creates exactly one default workspace and owner membership. |
| 10 | Add categories and payment method management | 7, 9 | Workspace-scoped CRUD, archive behavior, and owner/editor rules pass. |
| 11 | Add financial accounts and opening-balance workflow | 7, 9 | Supported account types/currencies, opening rules, and authorization validated. |
| 12 | Implement transaction/split/ledger posting and idempotency core | 10, 11 | Atomicity, amount precision, duplicate handling, constraints, and reconciliation tests pass. |
| 13 | Add income and expense web flows and APIs | 8, 12 | Split totals, currencies, ledger movements, and audit metadata verified. |
| 14 | Add transfers, reversal, and correction flows | 12, 13 | Transfers excluded from income/expense; reversals reconcile balances exactly. |
| 15 | Add paginated transaction history, search, filters, and details | 13, 14 | Stable cursor paging; workspace and cache isolation tests pass. |
| 16 | Add dashboard balances and financial summaries | 12, 13, 14 | Period/timezone and per-currency totals reconcile to ledger/transaction facts. |
| 17 | Add reports and charts for the initial scope | 15, 16 | Bounded database aggregates, currency-safe output, accessible empty/error states. |
| 18 | Add profile/settings, data export, and account deletion workflows | 8, 9, 15 | Authenticated export/deletion lifecycle and retention behavior documented/tested. |
| 19 | Implement bot runtime foundation and deployment configuration | 3 | Dockerized bot starts safely; no token is required for basic health/startup. |
| 20 | Implement secure Telegram account linking and unlink/recovery behavior | 8, 9, 19 | Single-use linking, immutable numeric ID, expiry, unlink, and recovery tested. |
| 21 | Add authenticated internal bot APIs and update/idempotency tracking | 12, 19, 20 | HMAC, replay protection, narrow permissions, and web/bot shared write path verified. |
| 22 | Implement bot commands, natural-language drafts, and confirmations | 13, 14, 16, 21 | Income/expense/transfer/balance/summary/history flows; ambiguous entries require confirmation. |
| 23 | Build restricted admin dashboard and audit trail | 6, 7, 12, 19 | Role protection, aggregate-only metrics, bot/system status, and admin log tests pass. |
| 24 | Complete security review, monitoring, backup/restore drills, and deployment hardening | 4, 7, 12, 18, 20, 21, 22, 23 | RLS/API threat checks, redacted telemetry, restore/reconciliation drill, and hosting review pass. |
| 25 | Run private pilot, resolve launch blockers, and release operationally | 24 | Support, incident, retention, commercial-hosting, privacy, and recovery runbooks approved. |

## Dependency View

```mermaid
flowchart TD
  T1[1 Scope] --> T2[2 Architecture]
  T2 --> T3[3 Monorepo]
  T2 --> T5[5 Supabase workflow]
  T3 --> T4[4 CI]
  T5 --> T6[6 Identity/workspace schema]
  T6 --> T7[7 RLS/tests]
  T7 --> T8[8 Web auth]
  T8 --> T9[9 Onboarding]
  T9 --> T10[10 Categories/methods]
  T9 --> T11[11 Accounts]
  T10 --> T12[12 Ledger core]
  T11 --> T12
  T12 --> T13[13 Income/expense]
  T13 --> T14[14 Transfers/reversals]
  T13 --> T15[15 History]
  T14 --> T15
  T12 --> T16[16 Dashboard summaries]
  T13 --> T16
  T14 --> T16
  T15 --> T17[17 Reports]
  T16 --> T17
  T8 --> T18[18 Export/deletion]
  T3 --> T19[19 Bot foundation]
  T8 --> T20[20 Telegram linking]
  T9 --> T20
  T19 --> T20
  T12 --> T21[21 Internal bot APIs]
  T20 --> T21
  T19 --> T21
  T13 --> T22[22 Bot features]
  T14 --> T22
  T16 --> T22
  T21 --> T22
  T6 --> T23[23 Admin]
  T7 --> T23
  T19 --> T23
  T4 --> T24[24 Hardening]
  T7 --> T24
  T18 --> T24
  T22 --> T24
  T23 --> T24
  T24 --> T25[25 Pilot/release]
```

## Delivery Principles

- Complete and test RLS before exposing tenant data through any web or bot feature.
- Land the ledger posting/idempotency core before income, expenses, transfers, or summaries; do not duplicate money rules in the bot.
- Treat every bot action as an API operation with the same authorization and atomicity tests as the web interface.
- Ship reports only with explicit timezone and currency semantics; no cross-currency totals without a stored conversion basis.
- Production launch is blocked until current Vercel terms/plan eligibility or VPS deployment, data protection, backups, restore, monitoring, account recovery, and incident handling are approved.

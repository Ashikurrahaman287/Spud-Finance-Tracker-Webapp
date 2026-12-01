# Finance Tracker: Project Overview

**Status:** Approved architecture baseline for Tasks 01-02  
**Scope:** Initial personal-finance record keeping; no investment, advanced budgeting, or savings-goal features.

## Product Goal

Finance Tracker is a multi-user SaaS for recording and reviewing personal cash flows. A user has a private default workspace and can use the web application or Telegram bot against the same Next.js API and Supabase PostgreSQL database. The admin dashboard is an operational interface, not a routine financial-data viewer.

## Initial Product Scope

| Area | Initial capabilities |
| --- | --- |
| Web user application | Dashboard; accounts; income and expenses; transfers; transaction history; categories; payment methods; financial summaries and charts; profile and settings; export |
| Accounts | Cash, bank accounts, bKash, Nagad, credit cards, savings accounts, and user-defined accounts; each account has one ISO currency |
| Telegram bot | Account linking; create income, expenses and transfers; balances; daily/monthly summaries; recent transactions; natural-language draft parsing with explicit confirmation when ambiguous |
| Admin | Admin sign-in and role checks; user lifecycle metadata; aggregate counts; bot/system health; audited admin actions; no unrestricted routine access to transactions |
| Shared platform | Supabase Auth, PostgreSQL, RLS, versioned migrations, server-side authorization, idempotent writes, and export/deletion workflows |

## Exclusions

The initial product does not include investment holdings/trading/valuations, advanced analytics for investments, advanced budgeting, savings goals, or their tables/modules. They require separate product and accounting design before any future inclusion.

## System Shape

- **Web:** Next.js App Router, React, TypeScript, Tailwind CSS, and stateless Next.js Route Handlers.
- **Data and identity:** Supabase PostgreSQL, Supabase Auth, RLS, and Supabase CLI migrations.
- **Bot:** Python with aiogram, containerized with Docker, long polling from an independent VPS. It calls narrowly scoped authenticated internal APIs and has no direct database credentials.
- **Monorepo:** GitHub, pnpm workspaces for TypeScript packages, and Python dependency management in `apps/bot`.
- **Deployment:** Portable Next.js Node runtime; Vercel-compatible for personal testing and container deployment on a VPS. The Telegram process remains outside Vercel in every mode.

See [System Architecture](02-system-architecture.md), [Database Blueprint](03-database-blueprint.md), and [API Architecture](06-api-architecture.md) for boundaries and data flows.

## Hosting Modes

| Mode | Intended use | Web hosting | Bot hosting |
| --- | --- | --- | --- |
| A: development/personal testing | Local development and genuinely personal, non-commercial testing | Vercel Hobby may host a small stateless Next.js app within current quotas. It must not be used for a commercial public SaaS. | Local Docker or a separate development process; no Telegram token is required by the scaffold. |
| B: commercial production | Public SaaS after commercial-use and privacy review | Vercel Pro only after checking current plan terms and confirming the intended commercial use is permitted, or a Dockerized Next.js Node server on a VPS. | Independent Dockerized Python long-polling service on a VPS. |

The app avoids Vercel-only storage, queues, background runtimes, and APIs so hosting can change without rewriting domain behavior. A plan upgrade alone must not be treated as legal approval; review current service terms before launch. The current Hobby terms explicitly restrict Hobby use to personal or non-commercial use. See the date-stamped limits and references in [System Architecture](02-system-architecture.md).

## Architecture Decisions

| Decision | Default | Reason / trade-off |
| --- | --- | --- |
| Tenant boundary | Workspace UUID on every financial record; membership authorizes access | Supports a private personal workspace now and optional collaboration later without user-ID checks scattered across tables. |
| Authentication | Supabase Auth email/password or email OTP; Google optional | Avoids custom password storage and keeps identity separate from application profile data. |
| Web-to-data access | Route Handlers use a verified Supabase session and user-scoped client; RLS is the database backstop | Keeps the service-role secret out of the browser and makes server-side authorization explicit. |
| Bot-to-data access | Signed, narrowly scoped internal HTTPS API; no direct SQL | Centralizes business rules, tenant authorization, validation, audit, and idempotency. |
| Financial representation | Signed integer minor units (`BIGINT`), ISO 4217 currency code, immutable ledger movements | Avoids floating point and supports auditable balance derivation. |
| Corrections | Reversal entries/transactions; no destructive edits of posted financial facts | Preserves history and makes reports reproducible. |
| Currency reports | Aggregate separately per currency; convert only using an explicitly selected and stored FX rate | Prevents invalid cross-currency totals. No default base-currency conversion is assumed. |
| Private response caching | `private, no-store` for authenticated financial responses | Prevents cross-user cache leakage and stale balance exposure. |
| Runtime model | Short request/response functions; no Vercel background worker or Telegram polling | Fits Hobby and remains portable to a standard Node server. |
| Initial transfer rule | Same-currency transfers by default; cross-currency transfers require explicit received amount and rate | Prevents implicit conversions and makes both ledger sides auditable. |

## Decisions to Confirm Before Production

1. Legal entity, applicable privacy/financial-data obligations, user jurisdiction, retention periods, and deletion exceptions.
2. Initial deployment region, Supabase project tier/region, backup retention, and recovery-point/recovery-time targets.
3. Whether users may add workspace members in the first release or whether workspaces remain single-user initially.
4. Supported currencies and whether cross-currency transfers are required at launch; the recommended launch default is to permit multi-currency accounts but only same-currency transfers until explicit FX UX and audit requirements are approved.
5. Admin access escalation policy, including whether any support workflow may ever view a user's private data. Default: no routine transaction access.
6. Email delivery and OAuth provider configuration; do not select a paid vendor until requirements and cost are approved.
7. Commercial deployment eligibility and terms for the chosen hosting provider; Hobby is non-commercial only.

## Primary Risks

- A missing or incorrect RLS predicate could expose another workspace's records; verify policies with cross-tenant tests before user data exists.
- A ledger write split across requests could create a partial transaction; all transaction, splits, ledger movements, and idempotency records must commit atomically.
- Financial data in logs, caches, exports, or Telegram messages can leak outside the database; redact and minimize these paths.
- A shared bot credential is a high-value service identity; restrict routes, rotate it, add replay protection, and monitor use.
- Hobby limits and non-commercial terms make it unsuitable for a commercial launch; choose a permitted production host before accepting paying users.

## Related Documents

- [System Architecture](02-system-architecture.md)
- [Database Blueprint](03-database-blueprint.md)
- [Financial Engine Rules](04-financial-engine-rules.md)
- [Authentication and Security](05-authentication-and-security.md)
- [API Architecture](06-api-architecture.md)
- [Repository Structure](07-repository-structure.md)
- [Development Roadmap](08-development-roadmap.md)

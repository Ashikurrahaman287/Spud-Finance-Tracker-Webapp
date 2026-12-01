# API Architecture

## Conventions

- Base path: Next.js Route Handlers under `/api/v1`; internal bot endpoints under `/api/internal/bot/v1`; admin endpoints under `/api/admin/v1`.
- HTTPS only. JSON request/response bodies use ISO currency codes, integer minor-unit values as decimal strings where JavaScript safe-integer limits could be exceeded, and UTC ISO-8601 timestamps.
- Authentication is verified server-side. The server derives the principal from the Supabase session or signed bot credential. A client-supplied `user_id` never determines authorization.
- Tenant resource routes require `workspace_id` (path or validated selection) and verify active membership, required workspace capability, and RLS. Records are fetched/updated only with both the resource ID and authorized tenant scope.
- Mutating transaction endpoints require an `Idempotency-Key` and run the complete transaction/split/ledger write atomically. Reuse with the same payload returns the original result; a different payload returns `409 Conflict`.
- Use cursor pagination, stable ordering by `(occurred_at,id)`, bounded page size (default 25, max 100 unless a route documents otherwise), and bounded report date ranges. Return `next_cursor`, never an unbounded transaction list.
- Private financial responses send `Cache-Control: private, no-store`. No shared cache, static generation, ISR, or cross-user response cache.
- Standard error envelope: `{ "error": { "code": "...", "message": "...", "request_id": "...", "details": [] } }`; do not expose SQL, secrets, stack traces, or another tenant's resource existence.

## Endpoint Groups

| Group | Example routes | Authentication and authorization | Responsibility |
| --- | --- | --- | --- |
| Authentication | Supabase Auth SDK flows; `GET /api/v1/session`; callback handlers as needed | Supabase Auth session; callback state/redirect validated | Registration, login, logout, OTP/email verification, OAuth callback, password recovery. Identity operations stay with Supabase Auth. |
| Profiles | `GET/PATCH /api/v1/profile`; `GET/PATCH /api/v1/settings` | Authenticated user; self only | Profile and preferences. Whitelist mutable fields; never accept platform role or user ID changes. |
| Workspaces | `GET/POST /api/v1/workspaces`; `GET/PATCH /api/v1/workspaces/{id}`; member/invite routes | Authenticated user; membership or owner capability | Create/select/rename/archive workspace and manage invitations/members. New workspace owner assignment is server-controlled. |
| Accounts | `GET/POST /api/v1/workspaces/{workspaceId}/accounts`; `GET/PATCH /api/v1/accounts/{id}`; archive route | Workspace member; editor/owner for writes | Create accounts and immutable opening balance; list/edit metadata; archive. Balance derives from ledger, not account update payload. |
| Transactions | `GET/POST /api/v1/workspaces/{workspaceId}/transactions`; `GET /api/v1/transactions/{id}`; `POST /api/v1/transactions/{id}/reverse` | Workspace member; viewer read, editor/owner post or reverse per policy | Income/expense creation, splits, filtered history, details, and correction/reversal. Never mutate posted amount in place. |
| Transfers | `POST /api/v1/workspaces/{workspaceId}/transfers`; `POST /api/v1/transfers/{id}/reverse` | Workspace editor/owner; both accounts in same authorized workspace | Atomic source/destination movement; same currency by default; explicit FX data and confirmation if cross-currency is enabled. |
| Categories and payment methods | `GET/POST/PATCH /api/v1/workspaces/{workspaceId}/categories`; parallel `/payment-methods` routes | Workspace member; writes owner/editor | Manage classifications and display metadata. Archive rather than delete references used by history. |
| Reports | `GET /api/v1/workspaces/{workspaceId}/reports/{summary|cash-flow|categories|balances}` | Workspace member; finite period, authorized accounts | Aggregate in database by workspace, time and currency; return per-currency results, timezone context, and optional explicitly converted reporting output. |
| Export and notifications | `POST /api/v1/workspaces/{workspaceId}/exports`; `/notifications` routes | Authenticated member/owner; reauthentication/rate limits for export | Bounded authorized exports and notification preferences. Large exports require a separately designed worker rather than a long function. |
| Telegram linking | `POST /api/v1/telegram/link-challenges`; `POST /api/v1/telegram/unlink` | Signed-in user; challenge one-use and short-lived | Create/revoke link challenge and show link status. Never link by mutable Telegram username. |
| Internal bot APIs | `POST /api/internal/bot/v1/updates/claim`; `/link/complete`; `/transactions/drafts`; `/transactions/confirm`; `GET /balances`; `/summaries`; `/transactions/recent` | HMAC-signed bot service request, timestamp/nonce, rate limits; API resolves linked Telegram numeric ID; narrow allowlist | Validate inbound update, deduplicate, create drafts, confirm writes, and provide minimum necessary user data. The bot has no database endpoint/credentials. |
| Admin | `GET /api/admin/v1/overview`; `/users`; `/bot/health`; `/system/health`; `GET /api/admin/v1/audit`; selected account status mutations | Authenticated platform admin verified server-side and at DB boundary; every mutation audited | Aggregates, user metadata/lifecycle, bot/system monitoring, admin logs. No routine cross-user transaction/balance browsing. |

Exact HTTP method, request schema, response schema, pagination cursor versioning, and per-role capabilities are finalized alongside each implementation task; the table is a contract proposal, not an implementation.

## Transaction Request Semantics

A transaction write includes the workspace path, kind, occurred-at instant, amount, currency, account/transfer references, description, optional payment method, and category splits where applicable. Server-side code:

1. Derives the actor from the verified session or validated linked Telegram identity.
2. Confirms workspace membership and role; ignores any client actor/user ID.
3. Validates amount precision, currency, date range, account/category/payment-method tenant ownership, and split sum.
4. Claims the idempotency key and writes all header/splits/ledger rows in a single database transaction.
5. Returns a stable transaction ID, status and request ID, with no hidden cache.

Natural-language input is a draft endpoint, not a direct write. The response identifies parsed fields and unresolved choices. The subsequent confirm endpoint requires the same linked user and an unexpired draft, and enforces idempotency again.

## Bot Request Signing

The bot signs canonical request components: HTTP method, normalized path, timestamp, nonce, and SHA-256 body digest using HMAC-SHA-256. The server verifies HTTPS context, signature in constant time, short clock window, one-time nonce, allowed route, body size, and service rate limits. The bot includes Telegram update ID and numeric actor ID; the server validates linkage and deduplicates the update. HMAC identifies the bot service, not an independently verified Telegram person, so the bot VPS and secret remain in the trusted computing base.

## Admin Limits

Admin APIs return only aggregate statistics or operational/account lifecycle metadata needed for support. User financial rows are not selected and filtered in the client; they are not returned at all in routine admin APIs. Admin role changes are not exposed as ordinary user APIs. Privileged actions require role verification, reason capture, audit log insertion, and least-privilege queries.

## Rate Limiting and Observability

Apply limits by IP and authenticated user/service identity to authentication, linking, bot actions, write endpoints, report windows, export, and admin routes. For serverless multi-instance consistency, do not rely solely on in-memory counters; use atomic database enforcement initially where suitable or approve a provider-neutral external limiter only when measured need justifies it. Add request IDs and aggregate latency/error counters; redact authorization headers, financial fields, and Telegram content.

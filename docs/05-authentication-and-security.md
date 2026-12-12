# Authentication and Security

## Identity and Sessions

### Public registration and login

- Use Supabase Auth as the identity provider. Initial choices: email/password or passwordless email OTP/magic link; optional Google OAuth after redirect URI, consent, and account-linking behavior are decided.
- Supabase Auth owns credential verification, password hashing, email verification, password recovery, OAuth tokens, and session issuance. The app does not store passwords.
- Use the supported Supabase SSR cookie flow in Next.js. Cookies must be secure in production, `HttpOnly` where applicable, `SameSite` appropriate to the flow, and scoped to the application. Refresh tokens are handled server-side by the official SSR client integration; do not put access/refresh tokens in local storage.
- Route Handlers verify the user from the server-validated session on every protected request. Never accept a client-supplied `user_id` as proof of identity.
- Logout revokes/clears the session. Password recovery and email changes use Supabase Auth flows and verified links; sensitive actions require recent authentication or reauthentication where available.
- Protect cookie-authenticated state-changing endpoints against CSRF using same-site cookie policy plus Origin/Host validation and an appropriate CSRF strategy. Do not weaken CSRF protections for internal bot routes; they use signed service authentication instead.

### Username rule

Supabase Auth does not natively provide arbitrary username/password login as a replacement for email/password. Do not fabricate username credentials or store passwords in profiles. If a Telegram username-based UX is later demanded, map the verified Telegram numeric ID to an existing Supabase user through the secure account-linking flow below; do not make Telegram usernames an authentication factor.

## Telegram Account Linking and Recovery

1. A signed-in user starts linking from account settings; the server creates a cryptographically random, single-use, short-lived nonce bound to that Auth user and intended workspace.
2. The user opens the bot's deep link and sends the nonce. The bot forwards it through the authenticated internal API.
3. The API verifies nonce expiry, single use, workspace membership, and Telegram update actor; then stores the immutable numeric Telegram `from.id` against the user. A Telegram username is never the identifier.
4. Notify the user through the established account channel and allow unlinking from the web session. Unlinking revokes the mapping and active bot access.
5. Linking/relinking requires a live web session. Recovery after losing both web access and Telegram identity uses Supabase email recovery and support verification, never Telegram username matching.

The internal API treats the bot as a privileged service boundary. A stolen bot secret could impersonate Telegram IDs at the internal API; mitigate through narrow routes, secret rotation, nonce/replay checks, source monitoring, explicit linked-ID resolution, rate limits, and incident procedures. This residual risk is not eliminated by HMAC alone.

## Authorization Model

### Workspace roles

| Role | Read workspace data | Create/edit drafts and post transactions | Manage accounts/categories/settings | Manage members/roles |
| --- | --- | --- | --- | --- |
| Owner | Yes | Yes | Yes | Yes, subject to owner safeguards |
| Editor | Yes | Yes | Limited by capability policy | No |
| Viewer | Yes | No | No | No |

Initial single-user workspaces have one owner. Workspace membership is the tenant grant; every record access checks active membership and the role/capability. Invitations are accepted by the authenticated invitee and cannot elevate the inviter or invitee to platform admin.

### Platform roles and admin boundary

Platform `admin`/support roles are distinct from workspace roles. Only a controlled operator process can grant/revoke them; never expose a user-facing role update endpoint. Enforce checks server-side and, where needed, in database policies. Admin dashboard provides aggregate platform counts, account status metadata, bot/system status, and admin logs. Routine admins cannot browse user transactions, descriptions, account balances, or exports. Any future exceptional support access requires a separately approved, time-limited, reason-coded, audited workflow and privacy review; default is no such workflow.

## PostgreSQL RLS

- Enable RLS on every table reachable through Supabase APIs, including profiles, settings, workspace members, financial accounts, transactions, splits, ledger, categories, payment methods, notifications, and integration tables.
- Tenant tables require active `workspace_members` membership for `auth.uid()` and matching `workspace_id`; writes additionally check role. Self-owned profile/settings policies use `auth.uid()`.
- Use workspace-aware foreign keys and constraints as well as RLS; one layer does not replace the other.
- If a security-definer helper is used to avoid recursive membership-policy evaluation, pin `search_path`, schema-qualify objects, revoke public execute, grant only the needed role, and test membership transitions and revoked users.
- Verify both allowed and denied behavior with at least two users in different workspaces, including REST/browser access, server API calls, nested joins, and attempts to change workspace IDs.
- Supabase secret keys (`sb_secret_...`, legacy `service_role`) bypass RLS. Keep them out of the browser and out of routine per-user business operations. If a narrowly scoped maintenance operation requires one, isolate that server module, authorize before use, and log the operation without logging sensitive payloads.

## Internal Bot API Authentication

- HTTPS only. The bot sends HMAC-SHA-256 over a canonical method, path, timestamp, nonce, and body digest using an independently generated high-entropy secret.
- The API rejects invalid signatures using constant-time comparison, timestamps outside a small configured window, reused nonces, oversized bodies, and unsupported paths/methods.
- Keep the secret in VPS and server-side environment configuration; rotate using an overlap procedure and revoke the old key. Never send it to the browser or include it in Docker images/source.
- Apply per-route and per-linked-user rate limits; do not depend on process-memory counters for horizontally scaled/serverless APIs. Use database-backed atomic limits or an approved rate-limiting service only when needed.
- The API maps Telegram numeric ID to an active linked account itself. Bot-supplied Auth user/workspace IDs are ignored or rejected. Limit bot APIs to allowed operations and return only the linked user's authorized data.
- Store Telegram update IDs and internal request nonces with uniqueness constraints to prevent replay and duplicate financial writes.

## Input, Output, and Application Security

- Validate every API body/query/path against server-owned schemas; set body, page-size, date-range, and report-window limits. Reject unknown or malformed fields where appropriate.
- Use parameterized Postgres/Supabase queries; no user-built SQL. Keep business invariants in one server/domain path and database constraints.
- Escape output in UI; validate external redirects; set secure headers including an appropriate CSP, `frame-ancestors`, `X-Content-Type-Options`, and referrer policy.
- Enforce CSRF protections for cookie-authenticated mutations. Use idempotency keys and optimistic concurrency for retryable writes.
- Do not log request/response bodies, auth headers, secrets, full Telegram messages, transaction descriptions, or unnecessary balances. Use request IDs and redacted reason codes.
- Rate-limit registration, recovery, linking, export, and write endpoints. Return generic auth errors where revealing account existence would enable enumeration.
- Review dependency updates and run static checks; keep lockfiles committed and container images minimal/non-root.

## Secrets and Environment

| Variable | Exposure |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | Browser-visible endpoint; not a secret |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Browser-visible `sb_publishable_...` key; RLS and Auth still control data access |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Legacy browser-visible public-key fallback when the publishable key is absent |
| `SUPABASE_SECRET_KEY` | Server only; `sb_secret_...` bypasses RLS and must never be prefixed `NEXT_PUBLIC_` |
| `SUPABASE_SERVICE_ROLE_KEY` | Legacy server-only fallback when the secret key is absent; must never be exposed or silently renamed |
| `TELEGRAM_BOT_TOKEN` | Telegram runtime credential and server-only Vercel initData verification secret; never in browser bundles, logs, or repository |
| `BOT_INTERNAL_API_SECRET` | Bot and server only; HMAC credential, rotate and restrict access |
| `NEXT_PUBLIC_APP_URL` | Optional canonical HTTPS origin for Auth email redirects; falls back to the current origin when unset |

Use local ignored `.env` files for development and the chosen host's encrypted environment-variable store for deployment. `.env.example` contains placeholders only. The web app prefers publishable/secret keys; legacy `anon`/`service_role` variables are explicit fallbacks for existing deployments. Normal user data access always uses the user's authenticated session, never the admin key. Rotate any accidentally exposed secret immediately and review logs/access.

## Telegram Update Verification and Abuse

With long polling, the bot receives Telegram updates from Telegram's HTTPS Bot API; webhook secret-token verification is not applicable until webhook mode is deliberately adopted. Validate update shape, actor presence, message limits, supported command/state, and update ID before forwarding actions. Never trust a message's displayed username or parsed natural-language text as authorization. Confirm ambiguous parsed amount, date, account, category, and transaction type with the user before posting. Dedupe updates and user actions separately.

## Audit, Export, and Deletion

- Append user activity metadata for authentication-sensitive events, linking/unlinking, membership/role changes, and financial corrections. Keep it redacted and bounded.
- Append admin action logs for role and account operations with actor, target, reason, timestamp, correlation ID, and outcome. Logs are not mutable by the actor they describe.
- Export requires an authenticated user and workspace authorization, generates only requested data, uses short-lived access, and avoids public/shared URLs. Do not generate large synchronous serverless exports; paginate/stream within bounded limits or provide a separately designed export worker for scale.
- Deletion disables access promptly, unlinks Telegram, and schedules deletion/anonymization of profile/workspace data consistent with legal obligations, financial record retention, backup retention, and audit policy. Define retention before production; a deletion request does not justify removing ledger evidence if legally required.

## Backup and Recovery

Confirm Supabase plan-specific backup/PITR availability and retention before production. Document RPO/RTO, access controls, encryption, key ownership, incident contacts, restore steps, and test schedule. Backups must be isolated from ordinary app credentials. Perform restore drills into a non-production project and reconcile ledger balances and transaction counts before relying on recovery. Vercel deployment availability is not a database backup strategy.

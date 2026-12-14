# Telegram Authentication and Financial Authorization Decision

## Decision

**Recommendation: retain the restricted backend gateway; do not delegate or persist a user's Supabase JWT in the Telegram bot.** Supabase Auth remains the sole user identity authority. Both web and Telegram OTP resolve an email to the same Auth UUID; the gateway resolves each Telegram identity against canonical Postgres `telegram_accounts` and validates workspace access inside each financial RPC.

This is a conditional architecture decision, not a production-readiness approval. The manual pairing-code UX has been removed in favor of automatic OTP login. The missing unlink/revocation path, caller-supplied Telegram ID provenance, legacy password-reset routes, and divergent Telegram Serverless identity path must be resolved or explicitly accepted before financial use is enabled.

No hosted project was contacted, no migration was applied, and no runtime or ledger code was changed for this audit.

## Current Request Flow

The active Python bot flow is:

```mermaid
sequenceDiagram
    actor U as Telegram user
    participant T as Telegram Bot API
    participant B as Python bot (aiogram)
    participant W as Next.js internal API
    participant S as Supabase service-role client
    participant D as Postgres RPC and ledger

    U->>T: /income or /expense, then draft answers
    T->>B: Update containing from_user.id
    B->>B: Private-chat FSM validates amount/category/date
    B->>U: Summary with Confirm and Cancel
    U->>T: Confirm callback
    T->>B: Callback containing from_user.id
    B->>W: HTTPS POST + HMAC(timestamp, nonce, method, path, body hash)
    W->>W: Verify HMAC, timestamp, nonce shape and body size
    W->>S: Consume nonce; invoke restricted RPC
    S->>D: Resolve Telegram mapping, profile, workspace, role and account
    D->>D: Check amount/category/date/idempotency; write transaction, split and ledger entry
    D-->>B: Transaction result
    B-->>U: Success message
```

The HMAC proves the caller possesses the bot-service secret. The RPC separately maps the submitted Telegram numeric ID to an active Supabase profile and workspace. These are distinct checks: HMAC alone does not establish which Telegram user originated the request.

Telegram association happens automatically after `/login` verifies an email OTP. The bot receives the Supabase Auth user UUID and short-lived access token, initializes the profile if necessary, requests an internal random pairing token, and submits it with Telegram's numeric `from_user.id` through the signed API. Only a token digest is stored with the Auth UUID and ten-minute expiry; the user never sees or enters the token. The service-only pairing RPC atomically consumes it and rejects conflicting Telegram-to-user associations.

## Security Audit

### HMAC and replay protection

- The Python client signs the HTTP method, path and query, timestamp, UUID nonce, and SHA-256 body digest with HMAC-SHA256. The configured shared secret must be at least 32 characters.
- The API validates the signature with a constant-time comparison, limits request bodies to 16 KiB, accepts timestamps within a five-minute past window and 30-second future window, and consumes each nonce through a database function. The nonce primary key prevents reuse; expired rows are cleaned up and accepted nonces expire after six minutes.
- The database nonce function is executable only by `service_role`. These checks prevent tampering and replay of captured requests, but do not prevent an authorized bot-secret holder from constructing a new request for another Telegram ID. No per-user rate limit is present in the internal routes.
- Bot exception logging uses stack traces for Telegram API failures. No explicit secret logging was found, but log redaction is not enforced by a dedicated allow-list and should be tested before production.

### Identity and database authorization

- Pairing is bound to the Supabase Auth identity returned by OTP verification. The token is random, stored as a digest, single-use, ten-minute limited, hidden from the user, and prevents linking one active Telegram ID to a different profile.
- Financial/category RPCs do not accept a Supabase `user_id` or `workspace_id` from the request. They resolve the submitted Telegram ID through an active `telegram_accounts` row, require an active profile, find active workspace membership, and require exactly one active workspace. Writes require owner/editor; summary/category reads allow active members.
- Bot RPCs are `SECURITY DEFINER`, pin `search_path`, disable row security internally, and are explicitly revoked from `PUBLIC`, `anon`, and `authenticated`; grants are to `service_role` only. The functions perform their own identity, workspace, account, category, amount, and idempotency checks.
- Direct web RLS is workspace-scoped. An active member can read transactions in that workspace; it is not creator-only isolation. The bot summary also returns workspace transactions. Cross-workspace separation is enforced, but members of one shared workspace intentionally share financial visibility under current policy.
- `service_role` bypasses RLS and has broad database authority. Function grants narrow the intended bot API surface but do not constrain a stolen service-role key. It is backend-only today; a key leak would have a larger blast radius than a bot RPC.
- The pairing API returns the linked Auth UUID to the bot even though the bot does not need it. Remove that response field as unnecessary identity disclosure.

### Linking, logout, and revocation

- Settings no longer issues or displays pairing tokens; it gives read-only association status and directs users to same-email OTP login in Telegram. The token remains an internal backend capability and is never sent as user-entered chat content.
- The web Telegram status API is read-only. There is no active unlink or revoke endpoint, and the Python bot has no `/logout` command. Signing out of the webapp does not mark `telegram_accounts` unlinked; bot authorization remains active until the mapping is revoked through another means.
- `provision_telegram_identity` and `lookup_telegram_auth_user` are legacy, service-role-only functions for a pre-created synthetic Telegram Auth identity. No active caller was found in the Python bot, Next.js source, or Telegram Serverless source. Their deployed usage still needs operator verification before any retirement. Do not use this path to create or link a second Auth identity for a web user.

### Supabase sessions and OTP

- The active `/login` and `/register` pages use Supabase email OTP. `verifyOtp` creates a Supabase Auth session, the profile ID is the Auth UUID, and workspace onboarding follows profile initialization. The browser/server integration uses `@supabase/ssr` cookies; protected server code validates claims, the proxy refreshes sessions, and the logout control calls Supabase `signOut()`.
- Supabase Auth is the source of web identity; application code does not store passwords in profile tables. However, the active forgot-password/reset-password routes still support password recovery and password updates. Therefore, the product does not yet satisfy a strict “no passwords” requirement. The old `AuthForm` also contains unused password sign-in/signup branches. Remove or explicitly retire these routes and align Auth settings/templates after confirming existing-account migration policy.
- The local and hosted Auth session lifetime, inactivity policy, and global revocation behavior have not been verified against a configured hosted project. Treat provider defaults as unverified. Never claim that web logout revokes the Telegram link; these are separate authorities.
- The Telegram Serverless Mini App has a separate OTP flow. The current registration service verifies email, uses the short-lived access token to initialize a profile, calls local-scope Auth logout, and does not retain a financial session. Its session endpoint returns `persistent_session_disabled`; the checked-in tgcloud schema contains pending-registration and Telegram-to-Auth-ID tables, not a session-token table. The helper for refreshable sessions is not wired into the runtime. The tgcloud README describes persisted access/refresh tokens and a session table, which conflicts with the checked-in runtime and must be corrected. That README also notes the runtime has no documented secret interface and no verified at-rest encryption guarantee for its database; do not select JWT delegation until an approved encrypted session store exists.
- Telegram Serverless stores a separate `telegram_identity_links` association in its own database. It is not the canonical Postgres `telegram_accounts` table and is not accepted by the Python bot's RPCs. Do not enable financial operations through this parallel mapping. Ordinary Telegram chats are not end-to-end encrypted; the Serverless Mini App correctly keeps email OTP entry out of chat messages.

## JWT Delegation vs. Gateway

| Criterion | Per-user Supabase JWT | Restricted backend gateway |
| --- | --- | --- |
| Security boundary | Supabase RLS can act directly as `auth.uid()`, provided every operation uses the correct user's token. A stolen refresh token is durable account access. | Backend and RPC must enforce identity and ownership. HMAC authenticates the bot service, not a user; a compromised service secret can request any linked Telegram ID unless update provenance is independently verified. A stolen service-role key is highly privileged. |
| User isolation | Natural identity context, but current RLS is workspace-member scoped, not creator-only. JWTs do not change that policy. | Explicit Telegram-to-Auth mapping plus workspace membership and role checks. Current implementation correctly isolates separate workspaces, not members within a shared workspace. |
| Token storage | Requires access and refresh token storage or repeated OTP. Telegram SQLite must not be assumed encrypted. | No per-user bearer token in the bot. Only the bot-service HMAC secret is stored in its runtime; Supabase secret remains server-side. |
| Complexity | Adds Telegram OTP UX, session lifecycle, refresh rotation, revocation, secure storage, and RLS-compatible RPC changes. | Keeps financial authority in Next.js/Postgres RPCs; requires HMAC key rotation, replay controls, identity resolution, rate limits, and defense against bot-service compromise. |
| Reliability | Refresh-token rotation and revocation must survive restarts and concurrent requests; current Serverless session endpoint is disabled. | No user-session refresh dependency. Current in-memory transaction drafts are lost on restart, but no financial operation is silently committed. |
| Telegram compatibility | A Mini App can collect OTP, but storing refresh credentials in the bot platform is currently an unapproved risk. The Python bot cannot reuse the web browser's cookie session. | Fits the current long-polling Python bot and signed internal API without moving user bearer credentials to Telegram. |
| Supabase compatibility | Most direct fit for RLS if a user JWT is safely available and policies encode the intended workspace behavior. | Works with Supabase RPCs, but `service_role` bypasses RLS; correctness depends on narrow server routes and carefully audited function checks. |
| Maintainability | Fewer backend authorization branches only after the session/token lifecycle is solved. | Centralizes identity resolution and operation validation for external channels; requires the gateway/RPC contract to stay narrow and covered. |

**Decision rationale:** Option B is more practical for this bot because the Python and Telegram Serverless runtimes do not currently provide an approved secure refresh-token store, and the Python bot does not have the web cookie session. A user JWT would add a persistent bearer credential without removing the need for linking or changing the workspace authorization model. Retain the gateway only with the controls below; HMAC is one layer, not proof of financial-account ownership.

## Required Target Design

1. Supabase Auth remains the only user authentication authority. Users authenticate on the web with email OTP; Telegram must not create synthetic or duplicate Auth identities.
2. Keep Postgres `telegram_accounts` as the sole authoritative Telegram-to-Auth mapping for financial access. Resolve it on every request; do not accept caller-supplied Supabase user or workspace IDs.
3. Keep Telegram association automatic after Supabase OTP verification. Bind an internal random, short-lived, single-use token digest to the verified Auth UUID; never render or log the token, and consume it against the Telegram identity from the update. Test same-email identity resolution, retry behavior, replay rejection, and conflicts.
4. Add authenticated web unlink/revoke and a private Telegram `/logout` path. Revocation must mark the canonical mapping inactive immediately, invalidate outstanding link requests, and make all subsequent RPCs fail closed. Record actor and time without logging bearer material.
5. Establish Telegram update provenance. Prefer a Telegram webhook received by a trusted backend endpoint with Telegram's configured webhook secret token; the endpoint should validate the raw update and derive `from.id` itself before invoking the same authorization RPC. If retaining long polling, document the bot process and its HMAC secret as a trusted identity-attestation boundary and explicitly accept the residual risk that its compromise can impersonate any linked ID. Do not describe the HMAC as user authentication.
6. Keep RPC operations narrow and validate active profile, active Telegram mapping, workspace count, role, account, category, amount, date, and idempotency on every write. Add per-Telegram-user and per-route rate limits, anomaly monitoring, secret rotation, and an incident kill switch. Keep the Supabase secret out of the bot and browser; audit whether a lower-privilege database credential or isolated RPC execution service can reduce the service-role blast radius.
7. Remove/retire password reset and unused password Auth UI if passwordless-only is a firm product requirement. Keep OTP responses non-enumerating, rate-limited, and out of ordinary chat. Verify OTP expiry and session policies in the selected Supabase project before launch.
8. Disable the separate Telegram Serverless identity-linking flow for financial actions or migrate it to the same web-authenticated linking endpoint and canonical Postgres mapping. Verify whether the legacy synthetic-identity provisioning RPC is used in any deployed environment before revoking its grants or removing it.
9. Keep internal pairing responses minimal and correct documentation that claims tgcloud stores persistent Supabase sessions.

## Session Lifecycle

- **Web login:** User requests an email OTP from Supabase Auth, verifies it, and receives the Supabase session for the existing Auth UUID. The SSR integration stores the session in cookies; protected server routes verify claims. Keep tokens out of local storage and logs.
- **Web refresh/expiry:** The SSR proxy refreshes a valid session as supported by Supabase Auth. Set and verify the intended access-token lifetime, inactivity/timebox policy, refresh-token rotation, and session revocation in the actual project. Expired/revoked sessions must fail closed and require another email OTP.
- **Web logout:** Call Supabase Auth sign-out and clear cookies. Test whether the chosen sign-out scope revokes only the current session or all sessions; do not infer Telegram unlink from web logout.
- **Telegram authorization:** Do not create a second Supabase session or persist access/refresh JWTs for the financial bot. Telegram is an external identity association authorized by a web-authenticated owner and checked server-side on each operation.
- **Telegram revocation:** Unlinking invalidates the Postgres mapping and pending pairing grants. Subsequent categories, summaries, and writes must return unauthenticated/forbidden without disclosing whether another Telegram ID is linked.
- **Account creation:** Email OTP through either interface resolves to the same Supabase Auth UUID. Profile initialization uses that UUID; Telegram must not create an alternate synthetic identity.

## Transaction Draft Reliability

- Drafts use aiogram `MemoryStorage`, keyed by the dispatcher FSM strategy for user/chat. Distinct users/chats do not share state. There is one active draft per user/chat; simultaneous tabs/devices or multiple bot processes do not share a durable lock or common draft store.
- Starting `/income` or `/expense` clears and replaces that user's previous draft without saving it or explicitly asking whether to discard it. `/cancel` and the Cancel button clear the draft. A process restart loses every in-progress draft; no database write happens before Confirm.
- Draft expiry is 20 minutes. Amount, category, description, summary, and confirmation paths check expiration before proceeding to a write; an expired draft is cleared and rejected. Expiry is checked when the next event arrives, not by a background cleanup task.
- After a successful API response the FSM is cleared. Repeated sequential callbacks no longer match the confirmation state. Concurrent confirm requests can still reach the API, but the stable draft UUID is used as the backend idempotency key and the database serializes/returns the existing transaction rather than inserting a second one.
- A timeout/error leaves the draft available for a retry with the same idempotency key. This avoids an unkeyed blind retry. Bot restart, process replacement, or a second poller can still lose or diverge draft state; only one polling process is supported.
- Summary commands are registered after state-specific free-text handlers, so while a draft is waiting for text, a command such as `/today` can be treated as invalid input instead of dispatching. Reorder command handlers or explicitly intercept commands in every FSM state in a later UX task.

Durable drafts are not part of this task. For a later task, use a backend-owned draft table keyed by Telegram ID and draft UUID, store only validated non-secret transaction fields, set an expiry and version/lease, and perform an atomic compare-and-set transition from `pending` to `confirmed`/`cancelled`. Confirmation should call the posting RPC with the same idempotency key in one transaction. Revalidate mapping, workspace, account, and category at confirmation; never store OTPs or Supabase refresh tokens in draft storage.

## Remaining Blockers and Verification

- Local Python bot tests: 20 passed with runtime warnings treated as errors.
- `pnpm telegram:test`: 31 passed, 1 failed. The `/start` dispatch test expects the older “do not send passwords” copy while the current handler says “do not send verification codes”; no runtime code was changed in this audit.
- No hosted Auth provider, session expiry/revocation, or production Telegram request was exercised. The Serverless session helper tests do not prove that a persistent session is wired into the runtime.

- Missing Telegram unlink/revoke support.
- HMAC caller can choose a Telegram ID; update provenance is not independently proven to the backend.
- Server-role credential is broad and bypasses RLS; RPC-only grants do not mitigate a leaked key.
- Password reset/update UI conflicts with a strict passwordless-only requirement.
- Workspace RLS allows all active workspace members to read transactions; confirm this shared-workspace behavior is intended for Telegram.
- Python bot and Telegram Serverless maintain different integration state. Serverless persistent sessions are disabled; its README and checked-in schema/runtime disagree about session-token persistence.
- Legacy synthetic Telegram Auth provisioning has no active source caller found, but deployed use is unknown.
- Hosted Auth settings, OTP email delivery, session expiry/revocation, service-secret rotation, Telegram update provenance, and end-to-end unlink behavior have not been verified. Local tests do not establish production readiness.

## Implementation Plan

1. Confirm the canonical product policy: web email OTP only, no Telegram-created Auth users, and workspace-member transaction visibility as intended.
2. Inventory deployed bot runtimes and callers of the legacy provisioning functions; select one active Telegram integration and disable or consolidate the other.
3. Keep the current automatic OTP-to-Telegram association; verify same-email identity resolution, retry behavior, replay rejection, and conflicts while keeping the one-use grant internal.
4. Add an authenticated unlink operation and private Telegram logout; make the mapping status the immediate authorization revocation switch.
5. Decide the Telegram update trust boundary. Implement a webhook verifier or formally accept and mitigate the trusted-poller/HMAC residual risk; add per-user rate limits and alerting either way.
6. Review service-role isolation, rotate secrets through the secret manager, remove the pairing response's Auth UUID, and verify that logs redact OTPs, HMAC secrets, pairing capabilities, and tokens.
7. Remove password reset/update routes and stale password branches if passwordless-only is approved; reconcile Auth and email template settings without deleting existing Auth users.
8. Add automated tests for link expiry/replay, unlink/revocation, source-provenance rejection, service-only RPC grants, expired web sessions, logout scope, same-workspace visibility policy, and no-secret logging.
9. Run local SQL/RLS and application tests, then separately complete a controlled hosted development-project review with an identified project and test identities. Do not deploy until the hosted session, revocation, and update-origin checks pass.

**Production status: not verified.** This document records a recommended design and observed local code paths; it is not a security certification or approval to enable public financial operations.
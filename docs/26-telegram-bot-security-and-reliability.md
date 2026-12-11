# Telegram Bot Security and Reliability

## Implemented Foundation

The bot has typed environment validation, async httpx, aiogram dispatch, Docker startup, non-root UID, long-polling entry point, and secret-excluding build context. It uses a signed, nonce-protected internal API and has no direct database access or Supabase key. Income/expense drafts use in-memory FSM state, explicit confirmation/cancellation, a 20-minute expiry, and a stable backend idempotency key.

## Remaining Security Work

The current gateway authenticates the bot service with HMAC and resolves Telegram pairing to a Supabase profile/workspace before invoking restricted `SECURITY DEFINER` RPCs. It does not carry an end-user Supabase JWT, so JWT-only delegation still needs a dedicated token-exchange design. The bot FSM is memory-only: interrupted drafts are discarded on process restart. Backend rate limiting and operator health credentials remain separate work.

## Reliability Rules

One poller only, graceful shutdown, bounded HTTP timeouts, no unkeyed financial retries, and backend idempotency are mandatory. Docker logs must remain stdout/stderr and redact secrets and financial payloads. Database transactions use the existing workspace-scoped RLS model; the bot RPCs remain executable only by `service_role` and resolve the linked Telegram user server-side.

## Verification

The bot pytest suite and rollback-wrapped local SQL checks pass. No real bot token or financial accounts were used for this implementation.

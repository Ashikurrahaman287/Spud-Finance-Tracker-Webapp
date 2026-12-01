# Telegram Bot Security and Reliability

## Implemented Foundation

The bot has typed environment validation, async httpx, aiogram dispatch, Docker startup, non-root UID, long-polling entry point, and secret-excluding build context. It has no direct database access and no account/financial handlers.

## Missing Security Prerequisites

Task21 remains blocked until bot update deduplication, internal HMAC signing/replay protection, durable pending-state handling, backend rate limiting, and operator health credentials are implemented. The existing `bot_updates` schema provides durable update uniqueness but no bot-side claim/confirmation flow is yet implemented.

## Reliability Rules

One poller only, graceful shutdown, bounded HTTP timeouts, no blind financial retries, and backend idempotency are mandatory. Docker logs must remain stdout/stderr and redact secrets and financial payloads.

## Verification

Python syntax and Docker image build pass. Runtime pytest remains unavailable in the Windows host `.venv` until dev dependencies are resolved by the project's uv toolchain; no real bot token was used.

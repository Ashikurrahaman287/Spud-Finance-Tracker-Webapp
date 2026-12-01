# Telegram Bot Foundation

## Runtime

The bot uses Python 3.14 in its container, aiogram 3.x, Pydantic Settings, httpx, and uv dependency management. Source uses the `finance_tracker_bot` package with `/start`, `/help`, `/settings`, and `/link` handlers. The command menu is registered with Telegram at startup, and `/help` describes the commands and their current limitations.

## Configuration

Environment variables:

- `TELEGRAM_BOT_TOKEN`
- `BACKEND_API_BASE_URL`
- `BOT_INTERNAL_API_SECRET`
- `BOT_ENVIRONMENT`
- `LOG_LEVEL`
- `REQUEST_TIMEOUT_SECONDS`

Pydantic Settings requires the Telegram token, valid backend URL, and a secret of at least 16 characters. `.env` is local-only and Docker build context excludes environment/secret files.

## Long Polling

The entry point initializes aiogram `Bot` and `Dispatcher`, registers the health/router, checks backend health, and starts long polling. It closes the httpx client and Telegram session during shutdown. One active polling process per bot token is required.

## Backend Authentication Dependency

The backend API client signs method, path, timestamp, nonce, and body digest with HMAC-SHA256. Next.js verifies signatures, enforces a five-minute timestamp window, and consumes each nonce through a service-only database function. The bot has no Supabase credentials and makes no database connection.

## Docker and Operations

The Dockerfile is based on Python 3.14 slim, installs frozen dependencies through uv, copies only source/config metadata, runs as UID 10001, and exposes no port. Docker Compose loads environment variables and uses no Redis or database container.

## Safety

`/start` does not create accounts. `/link <code>` consumes a short-lived, one-use code generated from the signed-in website Settings page. `/Debt` (expense shortcut) and `/Income` post through service-only database RPCs; `/Today`, `/L7`, and `/L30` show linked-user summaries. These require migration `20261201001000` and matching Vercel server-only secrets. Debt/loan balances, bot transfers, and account creation remain unsupported. Bot commands are restricted to private chats for linking and finance operations.

## Verification

Python sources compile successfully. The Docker image builds successfully and runs as the configured non-root UID. pytest and uv executables are available in the repository/container toolchain for later tests, but pytest is not currently installed in the host `.venv` and no real bot token was used.

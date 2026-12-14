# Telegram Bot Foundation

## Existing Python Runtime

The bot uses Python 3.14 in its container, aiogram 3.x, Pydantic Settings, httpx, and uv dependency management. Source uses the `finance_tracker_bot` package with `/start`, `/help`, `/settings`, `/login`, and finance handlers. The command menu is registered with Telegram at startup, and `/help` describes the commands and their current limitations.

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

`/login` verifies an email OTP through Supabase Auth and automatically associates the Telegram numeric ID with that same Supabase Auth user. The bot uses a short-lived, single-use backend token internally; users do not generate or share pairing codes. Repeated login resolves the same email to the same Auth UUID, and existing Telegram associations are protected by database uniqueness constraints. `/debt` and `/credit` manage principal balances through separate debt/credit records and balanced transfer entries; repayments/collections keep principal out of income and expenses, while interest and fees post as separate income/expense transactions. `/income`, `/expense`, `/Today`, `/L7`, and `/L30` remain available. Debt/credit commands require migration `20261211000300_debt_credit_management.sql` as well as the existing bot operations and transaction category/date migrations. Bot transfers and account creation remain unsupported. Bot commands are restricted to private chats for login and finance operations.

## Verification

Python sources compile successfully. The Docker image builds successfully and runs as the configured non-root UID. pytest and uv executables are available in the repository/container toolchain for later tests, but pytest is not currently installed in the host `.venv` and no real bot token was used.

## Telegram Serverless Foundation

The JavaScript foundation is a separate pnpm workspace app at `apps/telegram-serverless`. It uses Telegram's official tgcloud layout and CLI, with `/start`, privacy-safe message handling, and unknown-command handling. Task 02 adds `/register` through a Telegram-hosted Mini App, server-side Supabase Auth REST calls, and an internal Telegram-ID-to-Supabase-user mapping. Passwords and OTPs are not entered in ordinary Telegram chat. Details and setup are in the [Telegram Serverless guide](../apps/telegram-serverless/README.md).

Telegram Serverless uses a platform-managed webhook, while the existing Python service uses long polling. Telegram does not support both update-delivery modes for one bot at once. Keep the Python service and its token unchanged during foundation work; before a same-bot cutover, stop the Python polling service and review the deployed tgcloud project state. A separate test bot is safer for deployment verification.

The current official tgcloud runtime documentation describes the platform SDK and project modules, but no application environment-variable/secret interface or arbitrary runtime npm imports. Supabase Auth REST uses only the public project URL and publishable key; it does not need `BOT_INTERNAL_API_SECRET` or a service-role key. Supabase access/refresh tokens are stored server-side in the bot's own SQLite, keyed by Telegram ID. The official docs do not state an at-rest encryption guarantee, so verify and approve this storage before production deployment. Hosted Supabase config and the tgcloud bot are not configured in this checkout.

See [the Telegram Serverless project guide](../apps/telegram-serverless/README.md) for registration, OTP, session lifecycle, deployment, security boundaries, and troubleshooting. No hosted authentication or live Telegram deployment has been verified.

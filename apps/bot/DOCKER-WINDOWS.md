# Run the Telegram bot with Docker Desktop on Windows

The Python bot runs locally in Docker and calls the existing Vercel APIs. The webapp remains on Vercel, and Supabase remains the authentication and database provider. This Compose service does not start automatically and does not include the webapp or database.

## Prerequisites

- Windows 10 or 11.
- Docker Desktop installed, running, and using Linux containers.
- This Git repository cloned locally.
- The Vercel app and Supabase project configured for the same environment.
- The Telegram Serverless runtime disabled for the bot token before starting local polling.

Only one process may poll or receive webhook updates for a Telegram bot token. Disable Serverless for this exact bot and ensure its webhook has been removed. The bot checks Telegram's webhook status at startup and refuses to start polling while a webhook is active. Do not start another polling copy with this token.

## Configure credentials

Run these commands from the repository root in PowerShell:

```powershell
Copy-Item .\apps\bot\.env.example .\apps\bot\.env
```

Edit `apps\bot\.env` locally. Set:

| Variable | Required | Purpose |
| --- | --- | --- |
| `TELEGRAM_BOT_TOKEN` | Yes | Bot API token for the single local polling runtime. |
| `BACKEND_API_BASE_URL` | Yes | HTTPS origin of the Vercel app, without an `/api` suffix. |
| `BOT_INTERNAL_API_SECRET` | Yes | Same random secret as the server-only Vercel variable; used for HMAC-SHA256 API requests. |
| `SUPABASE_URL` | Yes | Supabase project URL, used for native email OTP. |
| `SUPABASE_PUBLISHABLE_KEY` | Yes | Public/publishable key used for Supabase Auth and profile confirmation. `SUPABASE_ANON_KEY` is accepted as a legacy fallback if this is absent. |
| `BOT_ENVIRONMENT` | No | Runtime label; defaults to `development`. |
| `LOG_LEVEL` | No | Python log level; defaults to `INFO`. |
| `REQUEST_TIMEOUT_SECONDS` | No | API request timeout; defaults to `10`. |

The bot does not need `SUPABASE_SECRET_KEY` or `SUPABASE_SERVICE_ROLE_KEY`. Never add either key to this file.

`.env` is excluded by the repository `.gitignore` and the bot `.dockerignore`. Keep it private to your Windows account; do not share, commit, or paste it into logs or screenshots. Verify Git will ignore it without displaying its contents:

```powershell
git check-ignore .\apps\bot\.env
```

Validate Compose syntax without printing resolved environment values:

```powershell
docker compose config --quiet
```

After building the image, validate required application settings without displaying secret values:

```powershell
docker compose run --rm --no-deps --entrypoint python bot -c "from finance_tracker_bot.config import Settings; Settings(); print('Bot environment is valid')"
```

## Start

```powershell
docker compose up --build -d bot
```

The container uses `restart: "no"` and runs only after this explicit command. A fixed container name also prevents Compose from creating multiple instances of this service.

## Stop gracefully

```powershell
docker compose stop bot
```

Docker sends SIGTERM and allows up to 30 seconds for shutdown. The container init process forwards the signal; aiogram handles SIGTERM, drains in-flight handlers for up to 20 seconds, and closes the API and Telegram clients.

## View logs

```powershell
docker compose logs -f --tail=100 bot
```

Use `Ctrl+C` to stop following logs; this does not stop the container.

## Inspect status and health

```powershell
docker compose ps bot
docker inspect --format '{{.State.Status}} / {{if .State.Health}}{{.State.Health.Status}}{{else}}no healthcheck{{end}}' finance-tracker-bot
```

The health check confirms the bot process exists and the Vercel `/api/v1/health` endpoint returns HTTP 200. It does not expose credentials or financial information.

## Rebuild after code changes

```powershell
docker compose up --build --force-recreate -d bot
```

This rebuilds/recreates the container only when manually requested.

## Remove the stopped container

```powershell
docker compose stop bot
docker compose rm -f bot
```

This removes only the local stopped container. It does not delete Supabase users, financial records, Vercel resources, or source files.

# Telegram Serverless Bot

This is the JavaScript Telegram Serverless runtime for Spud Finance Tracker. It is an isolated pnpm workspace package using Telegram's official tgcloud CLI. It calls existing user-scoped Next.js APIs with verified Supabase sessions; Supabase PostgreSQL remains the financial source of truth. The Python bot is preserved as the reference runtime.

## Current Behavior

- `/start`, `/register`, `/login`, and `/logout` are implemented. Registration and login use passwordless email OTP in the Telegram Mini App; OTP codes are never accepted in ordinary chat.
- Successful verification persists the Supabase session for that verified Telegram ID and links the identity in Supabase after Vercel verifies the bearer session and Telegram-signed initData.
- `/income`, `/expense`, `/cancel`, `/debt`, `/credit`, `/today`, `/l7`, and `/l30` use the user's Supabase session and existing Vercel user-scoped APIs. Drafts and update-dedupe markers live in Telegram KV; financial records and reports remain in Supabase.
- The Python bot's HMAC internal gateway is unchanged. tgcloud cannot receive the shared HMAC secret through a documented runtime secret interface, so it uses the user's verified Supabase bearer session instead of embedding that secret.

## Local Development

Prerequisites: Node.js 20.9 or newer and pnpm 12.x, matching the monorepo.

From the repository root, install the pinned CLI and run local unit tests:

```powershell
pnpm install --frozen-lockfile
pnpm telegram:test
```

These tests exercise command parsing and dispatch with a fake sender; they need no Telegram token, Supabase credentials, Docker, or network access. Auth and registration tests use injected mock fetch/storage adapters and do not send real email or create hosted users.

For a platform-run smoke test, first complete the BotFather setup below and log in from this directory. `tgcloud run` executes the local handler on Telegram's platform and uses the real Bot API, so replace the example chat ID with your own private chat ID and expect a real message to be sent:

```powershell
Set-Location apps/telegram-serverless
pnpm exec tgcloud run handlers/message '{ chat: { id: 123456789 }, text: "/start" }'
```

## Supabase Configuration

The deployed tgcloud runtime has no documented application environment-variable or secret interface. Public Supabase config and the Vercel API origin are placeholders in `tgcloud/lib/public-config.js`; set them only for a confirmed test project before a test deploy. The URL, publishable key, and API origin are public. Never put `SUPABASE_SECRET_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `BOT_INTERNAL_API_SECRET`, `TELEGRAM_BOT_TOKEN`, or `TGCLOUD_TOKEN` in a deployed tgcloud module.

The local Supabase CLI currently reports `http://127.0.0.1:54321` and a generated `sb_publishable_...` key. That loopback URL is not reachable from Telegram's remote runtime and is not the hosted project configuration. To inspect only local public values in PowerShell, run:

```powershell
pnpm exec supabase status --output env | Select-String -Pattern '^(API_URL|PUBLISHABLE_KEY)='
```

No hosted project URL or publishable key is configured in this checkout. Do not infer the hosted project ref from `project_id = "finance-tracker"` in `supabase/config.toml`.

The local Auth config enables email signup and confirmation, uses eight-digit OTPs with a one-hour lifetime, enforces 12 characters with upper/lowercase, digit, and symbol, and rate-limits email sends to one per 60 seconds. The checked-in confirmation template contains `{{ .Token }}`. A hosted project still needs matching Auth settings and a working SMTP provider; those cannot be verified from this repository.

## Registration and Session Design

The `/register` and `/login` commands open distinct modes of the same Mini App. The Mini App calls the `registration` endpoint through `Telegram.WebApp.Serverless.call`; Telegram verifies endpoint initData. Signup uses `create_user: true`, login uses `create_user: false`, and OTP codes are entered only in the Mini App. Successful verification initializes the profile, saves/refreshes the Supabase session for the Telegram ID, and sends the raw signed initData with the user bearer to the Vercel identity-link route. Vercel independently verifies both proofs and writes the canonical association through the existing restricted pairing RPC. No credentials or codes are sent in chat.

Signup responses remain generic: code does not inspect Supabase identity arrays or disclose whether an email exists. Invalid and expired OTP responses are combined. Supabase's email-send interval is supplemented by per-Telegram-user limits of three signup starts, three resends, and five OTP verifications per hour. Pending registration records contain only email, mode, and expiry; passwords and OTPs are sent in the request and never written to SQLite/KV or logs. `/cancel` and expiry clear pending records and their lock. The user never enters a pairing code; Vercel creates an internal one-use digest for the existing restricted pairing RPC after verifying both proofs.

The tgcloud SQLite tables are **not** financial tables: `telegram_pending_registrations` stores email/mode/expiry, `telegram_identity_links` caches a Telegram ID to Supabase Auth UUID association, and `telegram_auth_sessions` stores the user's access/refresh tokens and expiry. The canonical link is also recorded in Supabase `telegram_accounts`. Sessions are keyed by Telegram ID from verified updates; refresh rotates both tokens and invalid sessions are deleted. Tokens are never returned to the Mini App or logged. Financial records, balances, categories, and reports are never stored in tgcloud. Two additive tgcloud schema changes are pending: the OTP `mode` column and the `telegram_auth_sessions` table. They require a reviewed tgcloud migration before a test deployment; neither was applied here.

**Production session-storage gate:** Supabase access and refresh tokens are bearer credentials stored in the tgcloud per-bot database. The reviewed public documentation does not state an at-rest encryption guarantee or provide an app-level encryption secret. Do not deploy persistent sessions to production until the owner verifies storage/access controls or approves a supported secure storage alternative.

## BotFather and Deployment

1. Use a dedicated test bot. In BotFather, enable **Serverless** and create its CLI Access token.
2. From `apps/telegram-serverless`, run `pnpm exec tgcloud login` and enter the CLI Access token. This differs from the Bot API token and is stored under Git-ignored `.tgcloud/`.
3. Configure the Supabase URL, publishable key, HTTPS Vercel API origin, and exact Mini App URL in `tgcloud/lib/public-config.js`. Do not deploy with placeholders or the local loopback URL.
4. Review `pnpm exec tgcloud status`, then `pnpm exec tgcloud push`. The first push prints the Mini App URL; set `TELEGRAM_MINI_APP_URL` in the same public config to that exact HTTPS URL ending in `/`, then push again.
5. Set `TELEGRAM_BOT_TOKEN` as a server-only Vercel value for initData verification. Keep `BOT_INTERNAL_API_SECRET` only in Python/Vercel for the existing Python HMAC gateway; tgcloud never reads it.
6. Confirm the webhook is in sync with `pnpm exec tgcloud webhook`. Test OTP, finance commands, and user-scoped API access with a dedicated test account only after hosted Auth/SMTP and the session-storage gate are approved.
7. Review the schema diff and run `pnpm exec tgcloud migrate` only for a dedicated test bot. This creates the additive `telegram_auth_sessions` table in Telegram Serverless SQLite; it does not touch Supabase PostgreSQL.

Do not deploy these authentication changes to production until hosted email OTP, session persistence/rotation, Telegram identity isolation, and the tgcloud database security gate are verified. No hosted Supabase project or tgcloud bot is linked in the current environment.

### Migrating the Existing Bot

The Python bot uses long polling, while Telegram Serverless uses a webhook. Telegram supports only one update-delivery mode per bot token at a time. Do not run both for the same bot. Before a same-bot cutover, stop the Compose Python bot (`docker compose stop bot`), confirm the tgcloud project and target bot in BotFather, then deploy and check the webhook. Keeping the Python service and its files intact makes rollback possible; do not restart it until Serverless has been disabled or the webhook has been removed. Prefer a separate test bot while validating this project.

## Security and Supabase Boundary

- The Telegram Bot API token is managed by Telegram Serverless and is not placed in this repository or an app `.env` file.
- `.tgcloud/` contains local CLI credentials and is Git-ignored. For CI, use the official `TGCLOUD_TOKEN` secret only for CLI deployment; never print it or include it in bot modules.
- Never add `SUPABASE_SECRET_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `BOT_INTERNAL_API_SECRET`, a password, or an OTP to tgcloud source, SQLite drafts, KV, or logs. Supabase session tokens are the only bearer material stored in the session table and remain behind the deployment storage approval gate.
- Supabase Auth requests run only in tgcloud endpoints using `sdk/fetch` and the public publishable key. The Mini App sends credentials only to those endpoints over HTTPS; the Vercel identity-link route receives the short-lived verified-session bearer and raw initData only during OTP verification.
- Ordinary Telegram chat is not end-to-end encrypted; password and OTP fields are therefore in the Mini App, never in chat messages.
- The existing Next.js internal bot routes still use HMAC and server-only Supabase credentials for Python. Serverless finance flows use user-session APIs protected by Supabase Auth and RLS; identity linking additionally verifies Telegram initData at Vercel.

## Troubleshooting

| Symptom                                                       | Check                                                                                                                                                                                          |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pnpm telegram:test` fails                                    | Run from the repository root with the workspace install complete; the tests require Node.js 20.9+.                                                                                             |
| `/register` or finance commands are unavailable              | Set the Supabase URL, publishable key, Vercel HTTPS API origin, and deployed Mini App URL placeholders in `tgcloud/lib/public-config.js`; configure Vercel secrets separately.                |
| No verification email arrives                                 | Check hosted email confirmations, SMTP delivery, rate limits, and that the Confirm signup template renders `{{ .Token }}`. The local template is not automatically copied to a hosted project. |
| Signup appears accepted but the email is already registered   | Expected anti-enumeration behavior. Do not retry registration; choose Sign in in the Mini App or use the website `/login`.                                                              |
| OTP is rejected                                               | Codes are numeric and expire after one hour under local settings; request a resend after the provider's 60-second minimum. Invalid and expired codes intentionally share one response.         |
| Auth tables are missing                                       | Push the schema and apply the reviewed tgcloud migration for the selected test bot; this is separate from Supabase SQL migrations.                                                             |
| Session refresh fails                                         | The mapping is retained but its invalid session is deleted; re-authentication requires the Telegram login flow planned for Task 03.                                                            |
| `tgcloud login` cannot link                                   | Enable Serverless for the intended bot in BotFather and use its separate CLI Access token. Do not use the Bot API token here.                                                                  |
| `tgcloud push` reports a revision conflict                    | Run `pnpm exec tgcloud fetch`, inspect `status`/`diff`, and reconcile deliberately. Avoid `--force`.                                                                                           |
| Bot receives no messages                                      | Check `pnpm exec tgcloud webhook`, confirm the message handler was pushed, and verify webhook synchronization.                                                                                 |
| Python polling stops or Serverless reports delivery conflicts | Stop the Python Compose service before using the same bot with Serverless; do not run polling and webhook delivery together.                                                                   |
| Hosted Auth is unavailable                                    | Confirm the hosted URL/key, email confirmations, SMTP, and the per-bot SQLite migration; this project intentionally fails closed while public config is placeholder.                           |

## References

- [Official Telegram Serverless documentation](https://core.telegram.org/bots/serverless)
- [Existing Python bot and migration notes](../../docs/22-telegram-bot-foundation.md)
- [Supabase web authentication contract](../../docs/11-authentication-implementation.md)

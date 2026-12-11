# Telegram Serverless Bot

This is the JavaScript Telegram Serverless foundation for Spud Finance Tracker. It is an isolated pnpm workspace package that uses Telegram's official tgcloud CLI. The existing Python bot, Next.js app, and Supabase migrations remain separate and unchanged by the runtime.

## Current Behavior

- `/start` sends a welcome message; `/register` opens the Telegram-hosted Mini App in a private chat.
- Email, password, and OTP are entered in the Mini App, not ordinary Telegram messages. Supabase Auth requests are made server-side with `sdk/fetch` and the publishable key.
- `/cancel` clears an in-progress registration. `/login` directs existing users to the current website login; Telegram login is not implemented yet.
- Unknown commands receive a helpful reply. Other message contents are not echoed, logged, or stored.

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

The deployed tgcloud runtime has no documented environment-variable or secret interface. Public Supabase config is therefore defined in `tgcloud/lib/public-config.js`; replace the URL and publishable-key placeholders with values from the intended **hosted** project before deploying auth functionality. These are public Auth credentials, not service keys. Never put `SUPABASE_SECRET_KEY`, `service_role`, `BOT_INTERNAL_API_SECRET`, or `TGCLOUD_TOKEN` in a deployed module.

The local Supabase CLI currently reports `http://127.0.0.1:54321` and a generated `sb_publishable_...` key. That loopback URL is not reachable from Telegram's remote runtime and is not the hosted project configuration. To inspect only local public values in PowerShell, run:

```powershell
pnpm exec supabase status --output env | Select-String -Pattern '^(API_URL|PUBLISHABLE_KEY)='
```

No hosted project URL or publishable key is configured in this checkout. Do not infer the hosted project ref from `project_id = "finance-tracker"` in `supabase/config.toml`.

The local Auth config enables email signup and confirmation, uses six-digit OTPs with a one-hour lifetime, enforces 12 characters with upper/lowercase, digit, and symbol, and rate-limits email sends to one per 60 seconds. The checked-in confirmation template contains `{{ .Token }}`. A hosted project still needs matching Auth settings and a working SMTP provider; those cannot be verified from this repository.

## Registration and Session Design

The `/register` command returns a Mini App button. The static Mini App calls the `registration` and `session` tgcloud endpoints through `Telegram.WebApp.Serverless.call`; Telegram supplies verified `ctx.initData.user.id`. Endpoints use Supabase Auth signup, signup OTP verification/resend, refresh-token, and the existing authenticated `ensure_authenticated_profile` RPC. They never import a Supabase npm package, use a service-role key, or send Auth credentials to the browser.

Signup responses are generic: code does not inspect Supabase identity arrays or disclose whether an email exists. Invalid and expired OTP responses are combined. Supabase's email-send interval is supplemented by per-Telegram-user limits of three signup starts, three resends, and five OTP verifications per hour. Pending registration records contain only email and expiry; passwords and OTPs are sent in the request and never written to SQLite/KV or logs. `/cancel` and expiry clear pending records and their lock. A verified identity is linked internally to the trusted numeric Telegram ID; no pairing code is used.

The tgcloud SQLite tables are **not** Supabase tables: `telegram_pending_registrations` stores email/expiry only, `telegram_identity_links` fixes a Telegram ID to one Supabase user UUID, and `telegram_auth_sessions` stores that user's access/refresh tokens and expiry. Sessions are keyed and queried only by verified Telegram user ID; refresh rotates both tokens, and revoked/invalid refreshes delete the session. Tokens are never returned to the Mini App or logged. No PostgreSQL migration or financial database is added.

**Production session-storage gate:** Supabase access and refresh tokens are bearer credentials. They currently reside in the tgcloud per-bot database, and the public Telegram Serverless documentation consulted here does not state an at-rest encryption guarantee or provide an app-level encryption secret. Do not deploy this session storage to production until the owner verifies Telegram's storage/access controls are acceptable or approves a supported encrypted/session-store alternative.

## BotFather and Deployment

1. Use a dedicated test bot. In BotFather, enable **Serverless** and create its CLI Access token.
2. From `apps/telegram-serverless`, run `pnpm exec tgcloud login` and enter the CLI Access token. This differs from the Bot API token and is stored under Git-ignored `.tgcloud/`.
3. Configure the hosted Supabase URL and publishable key in `tgcloud/lib/public-config.js`. Do not deploy with placeholders or the local loopback URL.
4. Review `pnpm exec tgcloud status`, then `pnpm exec tgcloud push`. The first push prints the Mini App URL; set `TELEGRAM_MINI_APP_URL` in the same public config to that exact HTTPS URL ending in `/`, then push again.
5. Confirm the webhook is in sync with `pnpm exec tgcloud webhook`. Test `/register` with a dedicated test account only after hosted Auth email/SMTP is configured and the session-storage gate above is approved.
6. Review the schema diff and run `pnpm exec tgcloud migrate` only for this test bot. This creates the three session/registration tables in Telegram Serverless's SQLite database; it does not touch Supabase.

Do not deploy these authentication changes to production until hosted email OTP, session persistence/rotation, Telegram identity isolation, and the tgcloud database security gate are verified. No hosted Supabase project or tgcloud bot is linked in the current environment.

### Migrating the Existing Bot

The Python bot uses long polling, while Telegram Serverless uses a webhook. Telegram supports only one update-delivery mode per bot token at a time. Do not run both for the same bot. Before a same-bot cutover, stop the Compose Python bot (`docker compose stop bot`), confirm the tgcloud project and target bot in BotFather, then deploy and check the webhook. Keeping the Python service and its files intact makes rollback possible; do not restart it until Serverless has been disabled or the webhook has been removed. Prefer a separate test bot while validating this project.

## Security and Supabase Boundary

- The Telegram Bot API token is managed by Telegram Serverless and is not placed in this repository or an app `.env` file.
- `.tgcloud/` contains local CLI credentials and is Git-ignored. For CI, use the official `TGCLOUD_TOKEN` secret only for CLI deployment; never print it or include it in bot modules.
- Never add `SUPABASE_SECRET_KEY`, `service_role`, `BOT_INTERNAL_API_SECRET`, a password, or an OTP to this project, SQLite, KV, or logs.
- Supabase Auth requests run only in tgcloud endpoints using `sdk/fetch` and the public publishable key. The Mini App sends credentials only to those endpoints over HTTPS.
- Ordinary Telegram chat is not end-to-end encrypted; password and OTP fields are therefore in the Mini App, never in chat messages.
- The existing Next.js internal bot routes still use HMAC and server-only Supabase credentials. This flow does not call or weaken those routes and makes no webapp changes.

## Troubleshooting

| Symptom                                                       | Check                                                                                                                                                                                          |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pnpm telegram:test` fails                                    | Run from the repository root with the workspace install complete; the tests require Node.js 20.9+.                                                                                             |
| `/register` says setup is incomplete                          | Replace all three `REPLACE_...` constants in `tgcloud/lib/public-config.js` with the hosted Supabase URL, `sb_publishable_...` key, and deployed tgcloud Mini App URL.                         |
| No verification email arrives                                 | Check hosted email confirmations, SMTP delivery, rate limits, and that the Confirm signup template renders `{{ .Token }}`. The local template is not automatically copied to a hosted project. |
| Signup appears accepted but the email is already registered   | Expected anti-enumeration behavior. Do not retry account creation; use the existing website `/login`. Telegram login will be implemented in Task 03.                                           |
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

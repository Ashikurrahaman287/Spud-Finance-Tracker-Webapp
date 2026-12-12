# Vercel and Telegram Serverless Deployment Guide

This guide deploys the Next.js web app to Vercel and the JavaScript Telegram bot to Telegram Serverless (tgcloud). Supabase is a separate hosted service. Follow the [production launch checklist](./31-production-launch-checklist.md) for the full release gate and the [production environment setup report](./34-production-environment-setup.md) for current blockers.

> **Status: deployment is not production-approved.** No Vercel project, hosted Supabase project, domain, or tgcloud bot is confirmed in this checkout. Use a dedicated test bot and non-production Supabase project first. Do not enter real financial data. Production Telegram sessions remain blocked until the owner verifies Telegram's database storage/access controls or approves a supported secure alternative.

## Deployment shape

```text
Browser / Telegram Mini App
          |
          +--> Next.js on Vercel --> Supabase Auth and PostgreSQL
          |          ^                         (source of truth)
          |          |
Telegram Serverless --+  user-scoped APIs with verified Supabase session
```

Vercel hosts the web app, Route Handlers, and server-side identity-link verification. Telegram Serverless runs the bot handlers and Mini App. Supabase Auth owns user identity and PostgreSQL owns all financial data. The Telegram runtime's public config contains only the Supabase URL, publishable key, Vercel API origin, and Mini App URL.

The Serverless runtime does not use the Python bot's HMAC gateway. Never put `BOT_INTERNAL_API_SECRET`, `SUPABASE_SECRET_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, or `TELEGRAM_BOT_TOKEN` in tgcloud modules or public config. The Serverless finance path uses the user's verified Supabase bearer session and user-scoped APIs. `TELEGRAM_BOT_TOKEN` is configured privately in Vercel for Telegram initData verification.

## 1. Prepare and validate

Use Node.js 24.x, Corepack, and the repository-pinned pnpm version. From the repository root:

```powershell
corepack enable
corepack prepare pnpm@12.25.1 --activate
pnpm install --frozen-lockfile
pnpm lint
pnpm typecheck
pnpm build
pnpm telegram:test
```

Resolve failures before deploying. Push the reviewed commit and root `pnpm-lock.yaml` to the intended GitHub repository. Do not commit `.env` files, `.tgcloud/`, or any credentials.

Choose the correct Vercel plan for the use case: Hobby is restricted to personal, non-commercial use. Use an eligible commercial plan for a commercial service. A successful deployment is not a production-readiness approval.

## 2. Deploy the web app to Vercel

1. In Vercel, import the intended GitHub repository.
2. Set **Root Directory** to `apps/web`.
3. Enable **Include source files outside of the Root Directory in the Build Step**. The app uses `packages/contracts`.
4. Select the Next.js preset, use Node.js `24.x`, and retain the detected output configuration. Do not use static export.
5. Deploy to Preview first. Verify build logs and use only non-production Supabase credentials there.

Set environment variables under **Project → Settings → Environment Variables**. Configure Preview and Production separately; do not copy production secrets into Preview.

| Variable | Value and handling |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | HTTPS URL of the Supabase project for this Vercel environment. |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Matching `sb_publishable_...` key. Public/browser-visible. |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Optional legacy public-key fallback only if the publishable key is not configured. |
| `NEXT_PUBLIC_APP_URL` | Canonical HTTPS origin for this environment; recommended for hosted Auth redirects. |
| `TELEGRAM_BOT_TOKEN` | Server-only Bot API token for the selected Telegram bot; required by the Vercel identity-link handler. |
| `SUPABASE_SECRET_KEY` | Server-only key for privileged Python-bot RPC operations, if those routes are enabled. Not used by tgcloud. |
| `SUPABASE_SERVICE_ROLE_KEY` | Legacy server-only fallback only if needed; do not expose it to the browser. |
| `BOT_INTERNAL_API_SECRET` | Server-only shared HMAC secret only when the Python polling bot is enabled. It is not used by Telegram Serverless. |

The Supabase URL and public key must belong to the same project. Never prefix a secret with `NEXT_PUBLIC_`. Set `TELEGRAM_BOT_TOKEN` to the Bot API token for the same bot configured in Telegram Serverless. Redeploy after changing variables.

### Configure Supabase Auth for the Vercel URL

In the matching Supabase project, set the Auth Site URL to the environment's canonical origin and add the exact callback URL `<origin>/auth/callback` to the redirect allow-list. Configure email confirmation to send the expected OTP (`{{ .Token }}`) and set up hosted SMTP before testing registration. Preview and production should use separate Supabase projects where possible. Do not use a local `127.0.0.1` Supabase URL from a remote runtime.

Before enabling financial routes, inspect the target project and migration history, review pending migrations, and apply them only to the confirmed non-production project first. Never run `db reset` against a hosted project. See the production checklist for the safe migration procedure.

## 3. Configure and deploy Telegram Serverless

Use a dedicated test bot while validating. Telegram Serverless uses webhooks; do not run it at the same time as Python long polling with the same Bot API token.

### Set public runtime configuration

Edit `apps/telegram-serverless/tgcloud/lib/public-config.js` for the confirmed test environment. Replace the placeholders with:

- `SUPABASE_URL`: hosted non-production Supabase HTTPS URL.
- `SUPABASE_PUBLISHABLE_KEY`: its matching public `sb_publishable_...` key.
- `BACKEND_API_BASE_URL`: the Vercel Preview origin only, with no route suffix or path.
- `TELEGRAM_MINI_APP_URL`: the exact HTTPS Mini App URL printed by the initial tgcloud push, ending in `/`.

These values are public. Do not add a private key or bot token here. Do not deploy while any `REPLACE_...` placeholder remains.

### Link the test bot and push

From PowerShell:

```powershell
Set-Location apps/telegram-serverless
pnpm exec tgcloud login
pnpm exec tgcloud status
pnpm exec tgcloud push
```

In BotFather, enable **Serverless** for the test bot and use its **CLI Access token** when `tgcloud login` prompts. This is different from the Bot API token. The CLI stores local credentials under `.tgcloud/`, which must remain untracked.

The first push prints the Mini App URL. Copy that exact URL into `TELEGRAM_MINI_APP_URL` in `tgcloud/lib/public-config.js`, then push again:

```powershell
pnpm exec tgcloud push
```

Review the target bot and deployment status before each push. Never use a force option to bypass an unexpected revision conflict; fetch and inspect the remote changes first.

### Apply the Telegram database schema

Telegram Serverless uses a separate per-bot SQLite/KV database; this is not Supabase PostgreSQL. The current registration/session features require the documented additive tgcloud schema changes. Review the proposed schema change and run the migration only against the dedicated test bot:

```powershell
pnpm exec tgcloud migrate
```

Do not migrate an unconfirmed production bot. This migration does not apply Supabase migrations. Verify the hosted Supabase migration state independently.

### Verify webhook and test flows

Set `TELEGRAM_BOT_TOKEN` as a server-only Vercel variable, then redeploy Vercel. From `apps/telegram-serverless`, check the webhook state:

```powershell
pnpm exec tgcloud webhook
pnpm exec tgcloud status
```

Use a dedicated test account and verify:

- `/start`, `/register`, and `/login` open the correct Mini App flows.
- OTPs are entered only in the Mini App, never sent through chat.
- Signup and login complete against hosted test Auth with working SMTP.
- Identity linking succeeds only for the authenticated Supabase session and Telegram-verified initData.
- User-scoped finance commands and reports work against the intended non-production data.
- Logout, session refresh, retries, and webhook delivery behave as expected.

Stop if session persistence, identity isolation, Supabase authorization, or webhook ownership does not match expectations. A green Vercel health endpoint only confirms that the web process responded; it does not verify Supabase or Telegram integration.

## 4. Production cutover gates

Do not use the sequence above as authorization to deploy a public financial service. Before a production cutover:

- Confirm the production Vercel project, plan, domain, and owner-approved Supabase project.
- Resolve the account-creation policy conflict recorded in `docs/34-production-environment-setup.md`.
- Complete migration review, hosted Auth/SMTP tests, RLS and financial isolation tests, and backup/restore planning.
- Verify the tgcloud session-token at-rest protections and obtain explicit approval for persistent session storage.
- Use production-only variables and a production Bot API token; never reuse development secrets.
- Confirm one update-delivery mode per bot token. For a same-token migration, stop the Python polling service before enabling the Serverless webhook, and do not restart polling until Serverless is disabled or its webhook is removed.
- Run smoke tests with a dedicated test identity and no real financial records; inspect Vercel and Telegram runtime logs for errors and secret leakage.

A Vercel rollback does not undo Supabase migrations or restore database data. Roll back the web deployment separately from any reviewed forward-fix to the database.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Vercel cannot resolve `@finance-tracker/contracts` | Confirm Root Directory is `apps/web`, root lockfile is used, and files outside the root are included in the build. |
| Mini App reports missing configuration | Confirm the four public config values are set, HTTPS, and contain no placeholders; push the updated tgcloud code. |
| Identity linking fails | Confirm Vercel has the matching server-only `TELEGRAM_BOT_TOKEN`, the Mini App sends signed initData, and the bearer session is valid. |
| Registration email does not arrive | Check hosted Auth confirmation settings, SMTP delivery, OTP template, rate limits, and redirect allow-list. |
| Finance API returns unauthorized | Confirm the session belongs to the current Telegram user and that the Vercel Preview points to the same Supabase project as tgcloud. |
| Telegram stops receiving updates | Check `tgcloud webhook` and ensure Python polling is stopped for that bot token. |
| tgcloud schema/table error | Confirm the reviewed `tgcloud migrate` ran against the intended bot; this schema is separate from Supabase. |

## Related guides

- [Development and Deployment Guide](./30-development-and-deployment-guide.md)
- [Production Launch Checklist](./31-production-launch-checklist.md)
- [Production Environment Setup and Deployment Preparation](./34-production-environment-setup.md)
- [Telegram Serverless Feature-Parity Checklist](./35-telegram-serverless-feature-parity.md)
- [Telegram Serverless package guide](../apps/telegram-serverless/README.md)

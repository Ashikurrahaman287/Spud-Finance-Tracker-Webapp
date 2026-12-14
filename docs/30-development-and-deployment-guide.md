# Development and Deployment Guide

This guide covers a clean Windows development setup, local Supabase, Vercel frontend deployment, and running the Telegram bot in Docker on an always-on laptop.

For the numbered go/no-go release process starting from Supabase login, follow the [production launch checklist](./31-production-launch-checklist.md).

> **Launch status: NOT independently verified for production financial use.** Website passwordless email OTP registration is implemented locally but has not been tested against hosted Auth. The account-creation policy conflicts with `TASK/Task07`'s Telegram-only rule and requires owner reconciliation. Production targets remain unconfirmed; see the [production setup report](./34-production-environment-setup.md).

## 1. What runs where

```text
Browser ──HTTPS──> Next.js app on Vercel ──> Supabase Auth / PostgreSQL
                                             (separate hosted project)

Telegram <──long polling── Docker bot on your laptop ──HTTPS──> Vercel API
```

- Vercel hosts the Next.js frontend and its Route Handlers.
- Supabase is a separately provisioned service. Development and production must use separate projects and credentials.
- Docker Compose runs only the bot. It does not host Next.js, PostgreSQL, or Supabase.
- Bot pairing and finance commands use signed internal Vercel APIs; they require the applicable additive migrations and matching server-only secrets. `/debt` and `/credit` track principal separately from income and expenses.
- `GET /api/v1/health` currently reports web-process status only. It does not verify Supabase connectivity or prove the bot's internal API authentication works.

## 2. Prerequisites

Install:

- Git for Windows.
- Node.js 24.x (the root package requires Node.js 20.9 or newer).
- Corepack and pnpm 12.25.1 (pinned by the workspace).
- Docker Desktop with the WSL 2 backend for local Supabase and/or the bot.
- Optional for direct bot development: Python 3.12+ and `uv`.
- A Supabase account/project only when you are ready to test hosted authentication.
- A Vercel account/project only when you are ready to deploy a frontend.

Check versions in PowerShell:

```powershell
node --version
corepack --version
corepack pnpm --version
git --version
docker --version
docker compose version
```

Use the repository's `pnpm-lock.yaml`; do not replace it with an npm or Yarn lockfile.

## 3. Get the code and install dependencies

```powershell
git clone <repository-url>
Set-Location <repository-folder>
corepack enable
pnpm install --frozen-lockfile
```

If `corepack pnpm --version` is not `12.25.1`, use the pinned version before installing:

```powershell
corepack prepare pnpm@12.25.1 --activate
pnpm install --frozen-lockfile
```

## 4. Configure and run the web app locally

Create the ignored local environment file:

```powershell
Copy-Item apps/web/.env.example apps/web/.env.local
```

Set these two values in `apps/web/.env.local` using a **development** Supabase project:

```dotenv
NEXT_PUBLIC_SUPABASE_URL=https://<development-project-ref>.supabase.co
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sb_publishable_<development-project-key>
```

The URL and publishable key are browser-visible by design. Database row-level security (RLS) and verified user sessions must protect data. Do not put a Supabase secret/service-role key in any `NEXT_PUBLIC_` variable. The signed Telegram API also needs the server-only `SUPABASE_SECRET_KEY` and `BOT_INTERNAL_API_SECRET` in the relevant Vercel environment.

Start the app:

```powershell
pnpm dev
```

Open `http://localhost:3000`. Stop the foreground process with `Ctrl+C`.

### Supabase Auth setup for local development

1. Create a Supabase **development** project, or use the optional local Supabase workflow below.
2. In Supabase Authentication settings, set the local Site URL to `http://localhost:3000`.
3. Add `http://localhost:3000/auth/callback` to the allowed redirect URLs. Keep the production domain out of the development project unless it is intentionally being tested there.
4. Enable email sign-up and email confirmation for the passwordless OTP flow. Configure the **Confirm signup** template to include `{{ .Token }}`; `/register` expects that emailed one-time code. For local Supabase, confirmation emails are captured by the local mail viewer rather than delivered.
5. Apply reviewed migrations only after confirming the target project and migration history. Hosted authentication and the complete user lifecycle have not yet been verified in this repository.

Website registration is available at `/register`. It requires migration `20261201001100_email_signup_profiles.sql`, Supabase email sign-ups and confirmation to be enabled, a Confirm signup template that sends `{{ .Token }}`, a production SMTP sender, and the correct callback allow-list. Users verify email, complete workspace onboarding, then may optionally pair Telegram from Settings. Hosted Auth setup and end-to-end flows have not been verified here.

### Optional local Supabase stack

Docker Desktop must be running. From the repository root:

```powershell
pnpm exec supabase --version
pnpm exec supabase config validate
pnpm exec supabase start
pnpm exec supabase status
```

Use the local API URL and publishable/anon key printed by `supabase status` in `apps/web/.env.local`; never copy a local secret key into browser-visible variables. Local Auth email messages can be inspected with the local mail viewer URL printed by the CLI.

To re-create a **disposable local database** from migrations:

```powershell
pnpm exec supabase db reset
```

This deletes local database data. Never use `db reset` against a hosted or production project. Shut down the local stack when finished:

```powershell
pnpm exec supabase stop
```

## 5. Daily development and validation

Run from the repository root:

```powershell
pnpm lint
pnpm typecheck
pnpm build
```

Current local result: all three commands pass. The production build generates the Next.js static pages and server-rendered API/page routes.

Other useful commands:

```powershell
pnpm exec supabase migration list --local
pnpm exec supabase test db
git status --short
```

Use `pnpm exec supabase test db` only where the local Supabase test dependencies are available. Never infer hosted-project health from a local migration test.

## 6. Deploy the frontend to Vercel

### Before importing the project

- Push the reviewed code and `pnpm-lock.yaml` to the intended GitHub repository.
- Run `pnpm lint`, `pnpm typecheck`, and `pnpm build` locally.
- Decide whether the app is personal/non-commercial or commercial. Vercel Hobby is restricted to personal, non-commercial use; choose an eligible commercial plan for a commercial service.
- Create or identify the correct Supabase project for the Vercel environment. Do not use development credentials for production.
- Do not announce Telegram financial operations as ready until the hosted migration, secrets, and end-to-end workflow have been verified.

### Create the Vercel project

1. In Vercel, choose **Add New → Project** and import the correct GitHub repository.
2. Set **Root Directory** to `apps/web`.
3. Enable **Include source files outside of the Root Directory in the Build Step**. The web app imports the workspace package in `packages/contracts`.
4. Select the Next.js framework preset. Let Vercel detect the output directory; do not set a static export directory.
5. Use Node.js `24.x` in the project settings.
6. Use the pnpm workspace lockfile at the repository root. If you need to override the install command, use `pnpm install --frozen-lockfile`. The app's package build script is `pnpm build`; do not use `next export`.
7. Deploy first to a **Preview** environment and inspect the deployment output before assigning a production domain.

Vercel's dashboard labels can change. If the monorepo build cannot resolve `@finance-tracker/contracts`, verify the root directory, root `pnpm-lock.yaml`, and the option to include files outside the root before changing package configuration.

### Environment variables in Vercel

For each intended Preview or Production environment, set only the actual values required by the web app:

| Name                                   | Value / handling                                                                                                             |
| -------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `NEXT_PUBLIC_APP_URL`                  | Canonical HTTPS app origin used for Auth email-change redirects; optional locally, defaults to the current origin.            |
| `NEXT_PUBLIC_SUPABASE_URL`             | URL of the Supabase project assigned to that Vercel environment.                                                             |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | That same project's publishable key (`sb_publishable_...`). Preferred public/browser-visible key.                             |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY`        | Legacy public key fallback; use only if no publishable key is configured. Must belong to the same project.                    |
| `SUPABASE_SECRET_KEY`                  | Same project's secret key. Server-only; required by signed Telegram RPC operations.                                           |
| `SUPABASE_SERVICE_ROLE_KEY`            | Legacy server-only fallback when `SUPABASE_SECRET_KEY` is absent. Existing installations may retain it; never expose or rename silently. |
| `TELEGRAM_BOT_TOKEN`                   | Server-only Vercel value used to verify signed Mini App initData during Telegram identity linking. Never expose to tgcloud modules or browser bundles. |
| `BOT_INTERNAL_API_SECRET`              | Shared random secret. Server-only; must match the value in the bot's private `.env`.                                         |

Add these values in Vercel **Project → Settings → Environment Variables**; never commit them. Configure Preview and Production separately to prevent an accidental cross-environment database connection. Redeploy after changing variables because they are applied at build/deployment time.

Keep all secret variables server-only in Vercel. The Python bot uses `BOT_INTERNAL_API_SECRET` to sign requests to the existing HMAC gateway. The JavaScript Telegram Serverless runtime cannot safely receive that shared secret, so it uses the user's verified Supabase bearer session for existing user-scoped APIs and Telegram initData proof for identity linking. `TELEGRAM_BOT_TOKEN` is required server-side in Vercel for that initData verification and is independently managed by the Telegram runtime; never put it in `NEXT_PUBLIC_*` or tgcloud source.

The web app uses `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` when present, otherwise `NEXT_PUBLIC_SUPABASE_ANON_KEY`. Normal browser and server requests use this public key with the authenticated user's Supabase session. Privileged bot RPCs use a separate `server-only` admin client; it prefers `SUPABASE_SECRET_KEY` and accepts `SUPABASE_SERVICE_ROLE_KEY` only as a backwards-compatible fallback. These keys must belong to the same project as `NEXT_PUBLIC_SUPABASE_URL`. The admin client does not replace the signed bot request check or the identity/workspace checks inside the RPCs.

### Supabase settings for the deployed domain

For the Supabase project used by a Vercel environment:

1. Set the Supabase Auth Site URL to the intended canonical site origin, for example `https://finance.example.com`.
2. Add the exact callback path `https://finance.example.com/auth/callback` to the Supabase redirect allow-list.
3. Configure the Vercel Preview hostname(s) only in a non-production project or only where explicitly intended. Do not add a wildcard redirect rule without reviewing its security implications.
4. Configure a reliable email delivery/SMTP solution before relying on verification or recovery emails for real users.
5. Recheck that the Vercel environment variables and Supabase project refer to the same environment.

The app's `/auth/callback` route exchanges the Auth code. A Vercel deployment alone does not configure Supabase redirects or email delivery.

### Domain and first production deployment

1. Add the approved domain under **Project → Settings → Domains**.
2. Add only the DNS records Vercel specifies for that domain; do not replace unrelated records.
3. Wait until Vercel reports the domain and HTTPS certificate are valid.
4. Update the matching Supabase Site URL and callback allow-list.
5. Confirm Production environment variables point to the intended Supabase project.
6. Promote/deploy the reviewed commit to Production.
7. Open the production URL over HTTPS, confirm the home page and `/api/v1/health` respond, and check Vercel function logs for runtime errors. The health endpoint verifies only web-process response, not database readiness.
8. Test sign-in, callback, session refresh, protected-page access, sign-out, and recovery only with a dedicated test identity after the matching hosted Auth configuration is in place.

### Vercel rollback

For a frontend-only failure, use Vercel's deployment list to promote the last known-good deployment. Check its environment variables and commit SHA before promotion. A code rollback does not revert Supabase migrations or recover database data; treat schema changes as a separate reviewed operation.

## 7. Hosted Supabase migration workflow (development first)

No hosted project for this application has been confirmed. The authenticated Supabase account inventory does not contain a matching project, while local CLI metadata references an unverified remote target. Do not link or use that target until the owner confirms the intended development or production project. Do not proceed to production until the development workflow and release gates are complete.

1. Create a dedicated Supabase **development** project. Keep its project ref, database password, and access token in a secure password manager.
2. Review every pending file in `supabase/migrations/` in order. There are nineteen numbered migrations in the current repository. Check compatibility with the actual hosted PostgreSQL version and inspect the remote schema/history before applying anything.
3. Authenticate the CLI interactively:

   ```powershell
   pnpm exec supabase login
   pnpm exec supabase link --project-ref <development-project-ref>
   ```

4. Confirm the selected ref and history before syncing:

   ```powershell
   pnpm exec supabase projects list
   pnpm exec supabase migration list --remote
   ```

5. Apply only reviewed, pending migrations to the confirmed development project using the CLI's supported `db push` workflow. Never use `db reset --remote`.
6. Verify schema, function grants, RLS policies, Auth behavior, and application flows in development. Run the SQL security/integrity tests against disposable/local data first.
7. Create a separate production Supabase project only after the readiness blockers below are closed and production launch is approved. Re-review all migrations and actual production history. Arrange appropriate backups before any production schema change; apply a forward-only migration through a controlled release, then verify it.

Do not assume that a clean local reset proves a hosted database is empty or compatible. Do not make production schema edits solely through the SQL Editor, rewrite migration history, or use a database reset to fix an applied migration.

## 8. Run the Telegram bot with Docker Compose on your laptop

### Important capability and security limitation

After applying the bot operations, transaction category/date, debt/credit, and `20261214000100_telegram_financial_activity_reports.sql` migrations and configuring server-only Vercel secrets, the bot can recognize the same Supabase identity after same-email OTP, record income/expenses, manage debt/credit balances, and show complete `/today`, `/l7`, and `/l30` activity. `/month` exports a monthly PDF or `.xlsx` report. Debt and credit principal are transfers; interest and fees are separate income/expense transactions. Bot transfers between user accounts and account creation are not supported. The new activity migration and Vercel route must be deployed before these report commands are used.

Therefore:

- Use a **test bot token** until the hosted integration has been verified end to end.
- Do not accept credentials in Telegram or rely on this bot as a substitute for review of financial records.
- Do not assume that a Docker container being "Up" means authenticated backend integration works.
- Do not use a production token until signed request authentication, replay protection, account linking, authorization, idempotency, and hosted bot workflows are tested.

### Create the local bot environment file

From the repository root:

```powershell
Copy-Item apps/bot/.env.example apps/bot/.env
```

Edit `apps/bot/.env` (ignored by Git). The names must match `apps/bot/src/finance_tracker_bot/config.py`:

```dotenv
TELEGRAM_BOT_TOKEN=<test-bot-token-from-BotFather>
BACKEND_API_BASE_URL=https://<your-vercel-preview-host>
BOT_INTERNAL_API_SECRET=<same-random-secret-configured-in-vercel>
BOT_ENVIRONMENT=development
LOG_LEVEL=INFO
REQUEST_TIMEOUT_SECONDS=10
```

`BACKEND_API_BASE_URL` is the origin only, without a path. Keep the token and secret private. The HMAC secret must exactly match Vercel's `BOT_INTERNAL_API_SECRET`. Set Vercel's `SUPABASE_SECRET_KEY` to the secret key for the project selected by `NEXT_PUBLIC_SUPABASE_URL`; it is used only server-side.

Before enabling bot writes, apply migration `20261201001000_telegram_bot_operations.sql` to the same Supabase project, set the two server-only Vercel variables above, and redeploy. Users sign in to Telegram with `/login` and the same email OTP used on the website; the bot associates the verified Telegram identity automatically. A linked account needs one active writable workspace and exactly one active account in its preferred currency for writes.

Commands: `/income` and `/expense` open confirmed transaction flows; `/debt` and `/credit` open principal balance management; `/Today`, `/L7`, and `/L30` show summaries. Debt/credit principal does not inflate income or expenses. The bot doesn't implement user-account transfers or account creation. Run `uv run --project apps/bot --group dev pytest apps/bot/tests` for bot tests.

### Build and start

Keep Docker Desktop running. In PowerShell at the repository root:

```powershell
docker compose config
docker compose build bot
docker compose up -d bot
docker compose ps
docker compose logs --tail 100 bot
```

The Compose service does not publish a port; it uses Telegram long polling and outbound HTTPS. The image runs as a non-root user. `restart: unless-stopped` restarts it after a process/daemon restart unless you explicitly stop it.

Follow logs while testing:

```powershell
docker compose logs -f bot
```

Stop or restart it:

```powershell
docker compose restart bot
docker compose stop bot
docker compose start bot
```

Remove the stopped container (does not delete source or `.env`):

```powershell
docker compose down
```

Never start two polling instances with the same Telegram bot token. For token rotation, stop the old container, replace the token securely in `apps/bot/.env`, then recreate the service:

```powershell
docker compose up -d --force-recreate bot
```

Do not print `.env` contents or run commands that echo secrets into logs. If a token is exposed, revoke it with BotFather and replace it.

### Keep the laptop available 24/7

Docker's restart policy does not keep a sleeping, powered-off, disconnected, or logged-out laptop available.

- Enable Docker Desktop's **Start Docker Desktop when you sign in** option.
- Keep the laptop on AC power and connected to a reliable network.
- Configure Windows power settings so sleep/hibernate do not stop the workload while plugged in. If the lid is closed, confirm its close action does not sleep the machine.
- Keep Docker Desktop and Windows updated, but schedule updates/reboots and verify the container after them.
- Do not expose Docker's daemon or publish a bot port to the public internet.
- Check `docker compose ps` and recent logs after Windows/Docker restarts.
- Protect the laptop account and disk because `apps/bot/.env` contains a bot token. Use device encryption and restrict local account access.

If the laptop sleeps, loses power/network, Docker Desktop quits, or Windows signs out/reboots without Docker restarting, the bot will be offline. For dependable business-critical 24/7 service, a managed always-on host is more reliable than a personal laptop.

## 9. Environment variable reference

| Variable                               | Consumer            | Secret?               | Required now                                        |
| -------------------------------------- | ------------------- | --------------------- | --------------------------------------------------- |
| `NEXT_PUBLIC_APP_URL`                  | Web Auth redirects  | No                    | Optional; recommended in production, current origin fallback otherwise |
| `NEXT_PUBLIC_SUPABASE_URL`             | Web app             | No                    | Required at web server startup                      |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Web app             | No                    | Required unless the legacy anon key is supplied     |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY`        | Web app             | No                    | Optional legacy fallback; same project as URL       |
| `TELEGRAM_BOT_TOKEN`                   | Bot container       | **Yes**               | Yes to poll Telegram                                |
| `BACKEND_API_BASE_URL`                 | Bot container       | No                    | Yes; Vercel origin for signed API and health checks |
| `BOT_INTERNAL_API_SECRET`              | Python bot + Vercel server | **Yes**          | Required for Python HMAC gateway; values must match |
| `TELEGRAM_BOT_TOKEN`                   | Vercel server + Telegram runtime | **Yes**     | Required for Supabase identity-link initData verification |
| `BOT_ENVIRONMENT`                      | Bot container       | No                    | Optional; defaults to `development`                 |
| `LOG_LEVEL`                            | Bot container       | No                    | Optional; defaults to `INFO`                        |
| `REQUEST_TIMEOUT_SECONDS`              | Bot container       | No                    | Optional; defaults to `10`                          |
| `SUPABASE_SECRET_KEY`                  | Vercel server only  | **Privileged secret** | Required for bot-only pairing/financial RPCs        |
| `SUPABASE_SERVICE_ROLE_KEY`            | Vercel server only  | **Privileged secret** | Optional legacy fallback; used only when secret key is absent |

Never commit `.env`, `.env.local`, or `apps/bot/.env`. The checked-in `.env.example` files must contain placeholders only.

## 10. Troubleshooting

| Symptom                                         | Check                                                                                                                                                               |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pnpm` not found                                | Run `corepack enable`, then `corepack prepare pnpm@12.25.1 --activate`.                                                                                             |
| Install reports lockfile mismatch               | Use the pinned pnpm version; do not delete or regenerate `pnpm-lock.yaml` casually.                                                                                 |
| Supabase config error / auth client throws      | Check both public variables in the correct `apps/web/.env.local` or Vercel environment, and verify they belong to the same project. Restart/redeploy after changes. |
| Callback redirects fail                         | Check the Supabase Site URL and exact allowed `/auth/callback` URL for the environment.                                                                             |
| Vercel cannot resolve workspace contracts       | Check Root Directory=`apps/web`, repository-root lockfile/install, and enable inclusion of source files outside the root directory.                                 |
| Docker says `.env` missing                      | Copy `apps/bot/.env.example` to `apps/bot/.env`; never rename or commit a real secret file as an example.                                                           |
| Bot settings validation fails                   | Compare the six variable names in `apps/bot/.env` with the table and `config.py`; the backend variable is `BACKEND_API_BASE_URL`.                                   |
| Bot requests return not configured              | Configure `SUPABASE_SECRET_KEY` and matching `BOT_INTERNAL_API_SECRET` as Vercel server environment variables, apply the new migration, then redeploy.              |
| Bot exits/restarts                              | Inspect `docker compose logs --tail 100 bot`; validate the test token and URL. Avoid printing environment variables.                                                |
| Bot transaction is rejected                     | Pair the Telegram account, complete workspace setup, and ensure exactly one active financial account uses the preferred currency.                                   |
| Debt principal appears in income/expense totals | Debt/credit principal should be transfer entries; only interest and fees are income/expense transactions. Verify that migration `20261211000300` is applied.         |
| `/api/v1/health` is green but data access fails | Health checks only the Next.js process. Verify Vercel runtime logs, Supabase project/keys, Auth redirect settings, migrations, and RLS separately.                  |

## 11. Production go/no-go checklist

Do not treat deployment as a production launch until all applicable items are verified:

- [ ] Development and production Supabase projects are separate and migrations have been reviewed/applied in the correct order.
- [ ] Hosted authentication, email delivery, callbacks, session behavior, and recovery are tested end to end.
- [ ] RLS and authorization tests include separate users/workspaces on the hosted-equivalent schema.
- [ ] Financial integrity, transfers, idempotency, reversals, reporting, and pagination have focused tests.
- [ ] Bot HMAC/signature validation, timestamp/nonce replay resistance, account linking, authorization, and financial workflows are implemented and tested.
- [ ] Admin RBAC is implemented and tested, or the feature is explicitly out of production scope.
- [ ] Vercel plan is appropriate for the product's commercial use; Preview and Production variables are isolated.
- [ ] Domain, HTTPS, Auth redirects, privacy-safe logs, monitoring, backups, and tested restore procedures are in place.
- [ ] Production smoke tests use a dedicated test identity and clearly labeled data.
- [ ] Production deployment has explicit owner approval.

Current status from this workspace: **NOT independently verified**. This guide makes no deployment, creates no hosted project, does not apply hosted migrations, and does not provide production credentials.

## Official references

- [Vercel monorepo setup](https://vercel.com/docs/monorepos)
- [Vercel build configuration and root directory](https://vercel.com/docs/builds/configure-a-build)
- [Vercel Node.js runtime versions](https://vercel.com/docs/functions/runtimes/node-js/node-js-versions)
- [Supabase redirect URL configuration](https://supabase.com/docs/guides/auth/redirect-urls)
- [Supabase API key types](https://supabase.com/docs/guides/api/api-keys)
- [Supabase production checklist](https://supabase.com/docs/guides/platform/going-into-prod)

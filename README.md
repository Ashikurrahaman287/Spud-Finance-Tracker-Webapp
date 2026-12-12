# Finance Tracker

Finance Tracker is a pnpm monorepo containing a Next.js web application, the existing Python Telegram bot, an isolated JavaScript Telegram Serverless foundation, shared TypeScript contracts, and Supabase migrations.

> **Before public financial use:** local web and bot checks do not verify your hosted Supabase project or Vercel secrets. Telegram pairing and finance commands require migration `20261201001000` plus matching server-only Vercel variables and hosted end-to-end testing. See the [development and deployment guide](docs/30-development-and-deployment-guide.md) and [production launch checklist](docs/31-production-launch-checklist.md).

Website account registration is available at `/register` with passwordless Supabase email OTP. It requires migration `20261201001100` and a configured Supabase confirmation email template and SMTP provider; hosted signup has not yet been verified. This web registration flow conflicts with the Telegram-only creation rule in `TASK/Task07` and needs an owner decision before production.

## Quick start (Windows PowerShell)

Prerequisites: Git, Node.js 24.x, pnpm 12.x, and optionally Docker Desktop plus Python 3.12+ and `uv` for bot development.

```powershell
git clone <repository-url>
Set-Location <repository-folder>
corepack enable
pnpm install --frozen-lockfile
Copy-Item apps/web/.env.example apps/web/.env.local
```

Set `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` in `apps/web/.env.local` to a development Supabase project, then run:

```powershell
pnpm dev
```

Open the URL printed by Next.js (normally `http://localhost:3000`). Without valid Supabase settings, pages can render, but authenticated features cannot work.

## Useful commands

Run from the repository root:

```powershell
pnpm lint
pnpm typecheck
pnpm build
pnpm exec supabase --version
pnpm exec supabase config validate
```

## Documentation

- [Development, Vercel deployment, Supabase setup, and Docker bot guide](docs/30-development-and-deployment-guide.md)
- [Ordered production launch checklist](docs/31-production-launch-checklist.md)
- [Production environment setup and deployment preparation](docs/34-production-environment-setup.md)
- [Telegram Serverless feature-parity checklist](docs/35-telegram-serverless-feature-parity.md)
- [Repository structure](docs/07-repository-structure.md)
- [Supabase infrastructure and safe migration workflow](docs/09-supabase-infrastructure.md)
- [Authentication implementation and current limitations](docs/11-authentication-implementation.md)
- [System audit and production readiness status](docs/29-complete-system-audit-and-production-readiness.md)

## Current status

- Frontend lint, TypeScript check, and Next.js production build pass locally.
- Supabase migrations are present; no intended Spud Finance hosted project is confirmed. The authenticated CLI account lists projects, but none is identified as this application's target.
- The Telegram Serverless runtime now implements OTP registration/login, Supabase session persistence, finance commands, debts/credits, and reports through the existing user-scoped Vercel APIs. It requires a reviewed tgcloud SQLite session-schema migration and approval of server-side token at-rest handling before deployment. See its [runtime guide](apps/telegram-serverless/README.md) and [feature-parity checklist](docs/35-telegram-serverless-feature-parity.md).
- The Python long-polling bot remains intact as the reference runtime and uses the existing HMAC internal gateway. Serverless instead uses a verified Supabase bearer session and Telegram-signed initData for linking because tgcloud does not expose an application secret interface. Do not run both update consumers with the same token.
- No production deployment has been performed or approved.

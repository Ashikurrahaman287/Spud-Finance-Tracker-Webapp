# Finance Tracker

Finance Tracker is a pnpm monorepo containing a Next.js web application, a Python Telegram bot, shared TypeScript contracts, and Supabase migrations.

> **Before deployment:** the Next.js app passes lint, type-check, and production-build checks. This does not mean the product is production-ready: no hosted Supabase project is configured, live authentication has not been verified, and the bot's signed internal API and financial workflows are not implemented. See the [development and deployment guide](docs/30-development-and-deployment-guide.md) for the full setup and launch gates.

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
- [Repository structure](docs/07-repository-structure.md)
- [Supabase infrastructure and safe migration workflow](docs/09-supabase-infrastructure.md)
- [Authentication implementation and current limitations](docs/11-authentication-implementation.md)
- [System audit and production readiness status](docs/29-complete-system-audit-and-production-readiness.md)

## Current status

- Frontend lint, TypeScript check, and Next.js production build pass locally.
- Supabase migrations are present; no hosted development or production project is linked.
- The bot can poll Telegram and respond with setup/help messages, but account linking and financial commands are not implemented.
- No production deployment has been performed or approved.

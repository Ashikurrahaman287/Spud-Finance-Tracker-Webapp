# Finance Tracker

A multi-user finance tracker foundation for a web application and Telegram bot sharing a secure backend and database. This repository contains approved architecture specifications, initial database migrations, a monorepo scaffold, and email/password authentication routes. Financial application features and Telegram connectivity are not implemented yet; live Supabase Auth flows require a configured development project.

## Technology

- Next.js App Router, React, TypeScript, Tailwind CSS, and Next.js Route Handlers
- Supabase Auth with `@supabase/ssr`, PostgreSQL RLS, and Supabase CLI migrations (local CLI configured; hosted project not connected)
- Python, aiogram, and Docker for the independent Telegram bot (scaffold only)
- pnpm workspace for TypeScript packages

## Repository Layout

- `apps/web`: minimal Next.js homepage and future APIs/UI
- `apps/bot`: Python bot package foundation; no Telegram connection or real token required
- `packages/contracts`: shared TypeScript contracts foundation; Python consumes HTTP/JSON
- `supabase/migrations`: ordered initial schema migrations; not applied to any hosted project
- `docs`: approved architecture, security, database, API, and roadmap specifications
- `docker-compose.yml`: bot-only local container wiring; no PostgreSQL or Redis service

See [docs/07-repository-structure.md](docs/07-repository-structure.md) for the full layout and [docs/08-development-roadmap.md](docs/08-development-roadmap.md) for the 25-task plan.

## Prerequisites

- Node.js 24.x (or a compatible supported release for the selected Next.js version)
- pnpm 12.x
- Python 3.14.x and `uv`
- Docker Desktop or Docker Engine for image builds
- Supabase CLI 3.4.0 is included in the pnpm workspace; Docker is needed only for local Supabase

## Local Setup

Install JavaScript dependencies from the repository root:

```powershell
pnpm install
```

The app and bot do not connect to Supabase or Telegram until configured. Copy `apps/web/.env.example` to ignored `apps/web/.env.local` for web Auth, and `apps/bot/.env.example` only when bot work begins. Example values are placeholders, not credentials.

Start the web application:

```powershell
pnpm dev
```

Open the local Next.js URL printed in the terminal.

## Development Commands

```powershell
pnpm dev          # Web development server
pnpm lint         # Web ESLint check
pnpm typecheck    # TypeScript check
pnpm build        # Production web build
pnpm format       # Format source and Markdown
```

Run the bot startup placeholder from the repository root:

```powershell
uv sync --project apps/bot
uv run --project apps/bot python -m finance_tracker_bot
```

It prints a startup message and exits without contacting Telegram. Polling is deliberately not configured yet.

## Docker

Build the bot image from the repository root:

```powershell
docker compose build bot
```

The image is intended for independent deployment on a VPS when the bot is implemented. No real token or production service is needed to build the scaffold. Do not run a production bot until authenticated internal API access, secret handling, update deduplication, and monitoring are implemented.

## Environment Configuration

`.env.example` lists placeholder names for future configuration. Root and app-level `.env*` files are ignored except tracked `.env.example` templates. `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` are browser-visible; RLS must protect all exposed data. `SUPABASE_SECRET_KEY`, `TELEGRAM_BOT_TOKEN`, and `BOT_INTERNAL_API_SECRET` are server/bot secrets and must never enter a browser bundle or Git history.

## Supabase Development

The repository includes a local-only Supabase CLI configuration. No hosted project, region, or credentials have been provisioned. Initial schema migrations are present and were tested in a disposable local PostgreSQL container, but were not applied to a Supabase stack or hosted database. See [docs/09-supabase-infrastructure.md](docs/09-supabase-infrastructure.md) for dashboard setup, safe project linking, hosted-development and local-Docker workflows, current Free-plan limits, and key handling.

```powershell
pnpm exec supabase --version
pnpm exec supabase config validate
pnpm exec supabase start  # Optional; local Docker stack only
pnpm exec supabase stop
```

No real credentials are included. No Supabase project or Telegram bot is connected. Live registration, verification email, login, and password recovery cannot be exercised until a development Supabase project is created and configured.

## Deployment

Vercel Hobby is restricted to personal, non-commercial use under its current terms and is not an appropriate production host for a commercial public SaaS. For commercial production, verify current Vercel Pro terms or deploy the portable Next.js Node application on a VPS. The Telegram bot stays independent of Vercel in every mode. See [docs/02-system-architecture.md](docs/02-system-architecture.md) for documented Hobby limits, legal caveats, and portability design.

## Status

- Architecture documentation: created for Task 01
- Monorepo, web, and bot foundation: Task 02 scaffold
- Email/password auth routes, cookie sessions, protected placeholders, and profile creation: implemented; live Supabase flows await development project configuration
- Hosted Supabase project linking/migration application, financial dashboard features, Telegram connectivity, and deployment: not implemented

See [docs/10-database-security-and-rls.md](docs/10-database-security-and-rls.md) for Task 05 access controls and [docs/11-authentication-implementation.md](docs/11-authentication-implementation.md) for Task 06 behavior and setup requirements.

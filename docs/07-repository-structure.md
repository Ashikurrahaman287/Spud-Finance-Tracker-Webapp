# Repository Structure

## Monorepo Layout

```text
finance-tracker/
├── apps/
│   ├── web/                         # Next.js user app, Route Handlers, and admin UI
│   └── bot/                         # Independent Python/aiogram service
├── packages/
│   └── contracts/                   # Versioned TypeScript API schemas/types (future)
├── supabase/
│   ├── config.toml                  # Supabase CLI project config (future)
│   └── migrations/                  # Ordered SQL migrations (future; none in Task 01/02)
├── docs/                            # Approved architecture and roadmap
├── .github/                         # Workflows and repository templates (when introduced)
├── docker-compose.yml               # Local bot/container wiring only; no database container
├── pnpm-workspace.yaml              # TypeScript workspace package globs
├── package.json                     # Root scripts and shared development tooling
├── .env.example                     # Placeholder configuration; no actual secrets
├── .gitignore                       # Secret/build/environment exclusions
├── .editorconfig                    # Shared editor defaults
├── .prettierrc.json                 # Formatting defaults
├── .prettierignore                  # Generated artifacts excluded from formatting
├── .dockerignore                    # Exclude secrets, VCS and local environments from images
└── README.md                        # Setup, commands, architecture references and status
```

### Web workspace

```text
apps/web/
├── src/
│   └── app/
│       ├── api/                     # Next.js Route Handlers, added by feature tasks
│       ├── layout.tsx
│       ├── page.tsx                 # Minimal project-identifying homepage only at scaffold
│       └── globals.css
├── public/                          # Static public assets only
├── next.config.ts
├── eslint.config.mjs
├── tsconfig.json                    # Strict TypeScript and @/* alias
└── package.json
```

The user dashboard and `/admin` UI share the Next.js app but use separate authorization paths. Keep domain operations and Supabase server clients in server-only modules; never import privileged secrets into client components. Route Handlers remain thin and stateless.

### Bot workspace

```text
apps/bot/
├── src/finance_tracker_bot/
│   ├── __init__.py
│   ├── __main__.py                  # Startup entry point; no token required in scaffold
│   └── handlers.py                  # Placeholder only
├── pyproject.toml                   # Python package and aiogram dependency metadata
├── uv.lock                          # Reproducible dependency lock, when generated
├── Dockerfile                       # Non-root, small Python image
└── .dockerignore
```

The bot consumes HTTP/JSON contracts and does not import TypeScript modules. Long polling starts only when bot configuration is deliberately implemented; the scaffold does not connect to Telegram.

### Contracts package

`packages/contracts` starts as an empty package foundation. Future API schemas may use a TypeScript validation library if the project approves its runtime/dependency cost. It is not a Python shared library; bot contracts remain HTTP/JSON and are validated independently in Python.

### Supabase

`supabase/migrations` contains ordered, reviewed SQL migrations once database work begins. Migrations are the schema source of truth. No application module should make undocumented production schema changes. Supabase CLI local services/configuration can be added later without introducing a second PostgreSQL service to Docker Compose.

## Workspace Responsibilities and Commands

- Root pnpm workspace includes `apps/*` and `packages/*`; scripts delegate dev, lint, typecheck, and build to the web workspace.
- Python dependencies are managed within `apps/bot` using `pyproject.toml` and a committed lockfile; Python is not installed through pnpm.
- Docker Compose contains only the bot service for local image/run checks. Supabase is an external planned provider; no Redis or PostgreSQL container is included.
- `.env.example` lists variable names and safe placeholders. Local `.env` files and all real secrets are ignored by Git.
- The repository can deploy web code either as a portable Node server or to Vercel; no Vercel-only API is a domain dependency.

## Naming and Boundaries

Package names use the `@finance-tracker/*` scope. Runtime secrets remain owned by their process: Supabase secret key is server-only; Telegram token and bot-to-API HMAC secret are bot/server secrets. No secrets are committed, copied into Docker build layers, or exposed through `NEXT_PUBLIC_` variables.

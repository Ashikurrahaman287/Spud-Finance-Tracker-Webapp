# Supabase Infrastructure

**Status checked:** 2026-12-01  
**Scope:** Repository and disposable-test configuration only. No hosted project was created or linked, no credentials were supplied, and no migration was applied to Supabase.

> **Historical snapshot:** This document records the repository state on 2026-12-01. Its migration count, authentication implementation notes, and bot API status have since changed. For current deployment targets, environment requirements, migration inventory, and readiness, use [Production Environment Setup and Deployment Preparation](./34-production-environment-setup.md). No Supabase project has been confirmed as the production target.

## Project Details

| Item | Current state |
| --- | --- |
| Hosted development project | Not created yet. The developer will create one manually in the Supabase Dashboard. |
| Hosted project reference | Not known; intentionally not recorded or configured. |
| Region | Not selected. Choose in the Dashboard based on the primary user location, latency, and applicable data-residency obligations. |
| Production project | Not created. Development and production must remain separate projects with separate keys and configuration. |
| Local CLI project label | `finance-tracker` in `supabase/config.toml`. This is a local CLI label only, not a Supabase project ref. |
| PostgreSQL version | The CLI-generated local config currently targets PostgreSQL 17. Confirm the hosted development server version before syncing or applying migrations. |
| Local migrations | Nine ordered SQL migrations are present under `supabase/migrations/`. The repository audit reports that migrations replay and SQL integrity/RLS suites pass in a disposable local environment. No hosted project is linked and no hosted migration has been applied. |

Supabase URL, project ref, region, database password, and API keys must come from the actual Dashboard after project creation. Do not infer them from this repository name or local `project_id`.

## Installed Tooling

- Supabase CLI `3.4.0`, pinned as a root `devDependency` and invoked with `pnpm exec supabase`.
- `@supabase/supabase-js` `2.120.0`, installed in `apps/web` for future use. No Supabase client, login flow, or database query is implemented in this task.
- Supabase CLI 3.4 creates JSONC by default. This repository uses the supported TOML format generated and converted by the official CLI, with the current schema declaration. `pnpm exec supabase config validate` validates it without contacting Supabase or starting Docker.

Useful local checks:

```powershell
pnpm install --frozen-lockfile
pnpm exec supabase --version
pnpm exec supabase config validate
```

The CLI is a project dependency, not a global machine install. Keep its exact version pinned so teammates and CI use the same schema/config behavior. Supabase CLI through npm/pnpm requires Node.js 20 or later; the repository uses Node.js 24.

## Hosted Development Project Setup

1. In the Supabase Dashboard, create one **development** project. Do not create the production project during this task.
2. Choose the region deliberately and record the actual project ref and database version in an approved team secret store or deployment inventory, not in this guide or source control. The database password stays in a password manager.
3. Install dependencies with `pnpm install`, then authenticate interactively from the repository root:

   ```powershell
   pnpm exec supabase login
   ```

   The CLI stores its access token in the user's local Supabase configuration. Never paste the token into chat, a file in the repo, or a terminal command that persists it in shell history.
4. Link only after confirming the Dashboard project is the intended development project:

   ```powershell
   pnpm exec supabase link --project-ref <development-project-ref>
   ```

   The CLI may prompt for the project database password. Enter it only into the interactive prompt; do not include it in a command, log, README, or migration. The hosted link is not currently configured.
5. Check the linked project before any remote operation:

   ```powershell
   pnpm exec supabase projects list
   pnpm exec supabase migration list --remote
   ```

   Verify the ref, environment, database version, existing migration history, tables, and data. A successful link does not prove a database is empty. Do not run remote `db reset`; it is destructive.

The future web `.env.local` should point only to this development project during local development. Copy placeholder names from `apps/web/.env.example` and fill them locally from the Dashboard's Connect dialog / API Keys page. `.env.local` is ignored by Git. Never set development variables to a future production URL or key.

## API Key Terminology

Supabase currently recommends the newer API key types. The legacy `anon` and `service_role` keys are being deprecated in early 2027; use the current names for new configuration.

| Variable | Key type | Exposure and use |
| --- | --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | Project URL | Public endpoint, not a credential. |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | `sb_publishable_...` | Public/browser-safe application key. It identifies the app, not the user. Auth and RLS still govern data access. |
| `SUPABASE_SECRET_KEY` | `sb_secret_...` | Server-only and privileged; maps to `service_role` and bypasses RLS. Not configured or used by the current scaffold. Never prefix with `NEXT_PUBLIC_`. |
| `BACKEND_API_BASE_URL` | Web app base URL | Bot setting; the current client calls the public `/api/v1/health` endpoint. No bot-only internal route is implemented. |
| `BOT_INTERNAL_API_SECRET` | App-specific setting | Required by bot configuration, but no current backend route validates it. It is not a working HMAC authentication boundary and must not be treated as production authorization. |
| `TELEGRAM_BOT_TOKEN` | Telegram credential | Bot process only; no real token is required or included. |

The root `.env.example`, `apps/web/.env.example`, and `apps/bot/.env.example` contain placeholders only. Copy the relevant template to an ignored local env file when needed. Never commit `.env.local`, `.env`, a project database password, a Supabase access token, a publishable key copied from a real project, or a secret key. Publishable keys are allowed in client bundles; secret keys are not.

## Development Workflows

### A. Hosted Supabase development project

- Run the Next.js app locally with `pnpm dev`.
- Set the web app's local env file to the hosted development URL and publishable key.
- Use Supabase Auth and Postgres only in that development project; keep production credentials entirely separate.
- No Supabase Storage bucket is created or needed yet. Avoid storing transaction attachments or other files until a product need and retention policy are approved.
- The bot does not need a Supabase URL or database credential. Current bot API health checking is unauthenticated by the backend; signed internal API authentication remains unimplemented.

### B. Optional local Supabase stack

The Docker-based local workflow is optional. It creates a separate local PostgreSQL/Auth/Storage/API stack and does not connect to the hosted project. The installed CLI documentation recommends allocating at least 7 GB of Docker memory for the full stack; skip this workflow on machines that cannot spare those resources.

```powershell
pnpm exec supabase start
pnpm exec supabase status
pnpm exec supabase stop
```

Local endpoints normally use API port `54321`, Postgres port `54322`, Studio port `54323`, and local email capture on `54324`; the authoritative values are printed by the CLI and may be changed in `supabase/config.toml`. Local credentials are generated for that local stack and are unrelated to hosted credentials. Store them only in ignored local env files. The CLI status/start output can contain local secret values: do not copy it into issue trackers, CI logs, chat, or this guide.

`supabase stop` preserves the local database volume. `supabase db reset` destroys and recreates the local database; use it only when deliberately testing migrations against disposable local data. Never add `--remote` to reset. No local stack was started in Task 03.

## Security Baseline

- Enable RLS on every exposed user-data table. RLS is the database isolation boundary; frontend filtering is never sufficient.
- Policies must derive identity from the authenticated Supabase JWT and authorize workspace membership/capability. Never accept a client-supplied user/workspace ID as proof of permission.
- Publishable keys are public by design; use them only with correct RLS and grants. Secret keys bypass RLS and must remain server-side.
- The bot uses narrowly scoped authenticated internal APIs, not direct database access or service credentials.
- Keep schema changes in reviewed, ordered migrations under `supabase/migrations/`. Do not make undocumented production schema edits in the SQL Editor.
- Keep development and production as distinct Supabase projects, environments, API keys, and CLI linking contexts. Verify the target before any remote CLI operation.
- Rotate leaked API/database/CLI credentials immediately, revoke the compromised value, inspect access logs, and remove it from any tracked history as appropriate.
- Do not enable paid add-ons, paid compute, database branching, PITR, custom SMTP, or other paid services without explicit approval.

## Supabase Free Plan Awareness

The following are the currently published Free-plan figures checked on 2026-12-01. They can change; confirm current Dashboard/pricing terms before relying on them. Included quotas are not a production availability or durability commitment.

| Resource / behavior | Current Free-plan detail | Design response |
| --- | --- | --- |
| Active projects | Up to 2 active projects | One development project uses the available slot; do not create production here. |
| Database storage | 500 MB per project | Keep rows compact, index only observed access paths, paginate, and watch usage. |
| File storage | 1 GB included | No bucket or attachments in the initial scope; financial records remain in PostgreSQL. |
| Egress | 5 GB included and 5 GB cached egress | Keep API responses bounded and avoid repeatedly transferring full histories. |
| Auth | 50,000 monthly active users included | Usage is not a forecast or suitability guarantee for public production. |
| API requests | Listed as unlimited on Free | Database compute, storage, egress, and service-abuse limits still apply. |
| Inactivity | Free projects may pause after one week of low/inactivity | Acceptable for development only; plan for manual unpause and downtime. |
| Backups | Free has no included automatic backups and database backups are not available for download | Export development data periodically with the CLI if needed and store exports securely off-site. Do not rely on Free for financial production recovery. |
| Logs | API/database log retention is 1 day | Keep application logs redacted; do not depend on these logs for long-term audits. |

Do not create unnecessary Storage objects, hold database connections per user/request, or add queues/workers solely to work around Free limits. Prefer short stateless API calls and Supabase's supported HTTP APIs. Avoid running frequent pollers and do not leave optional local containers running when not in use.

## Backup and Production Separation

For development, avoid putting real customer financial data in the project. If useful test data is needed later, create synthetic fixtures and keep them in reviewed local seed files only. A CLI `db dump` export is a manual logical backup, not an automatic recovery system; protect its contents, encrypt storage, restrict access, and test restoration.

Before commercial production, create a separate project, review the selected plan and terms, region, retention/legal requirements, automated backup/PITR costs, restore objectives, custom email needs, and access controls. Verify the actual database version and migration history. Run reviewed migrations against an isolated development environment first; after approval, apply only reviewed pending migrations to the verified production project through a controlled release process. The current repository is not linked to any hosted project.

## Official References

Checked 2026-12-01; plan features and CLI behavior can change.

- [Supabase CLI getting started](https://supabase.com/docs/guides/local-development/cli/getting-started)
- [CLI configuration](https://supabase.com/docs/guides/local-development/cli/config)
- [CLI config formats and validation](https://supabase.com/docs/guides/local-development/cli/config-formats)
- [CLI workflows and safe project linking](https://supabase.com/docs/guides/local-development/cli-workflows)
- [Supabase API keys](https://supabase.com/docs/guides/api/api-keys)
- [Supabase pricing and Free-plan quotas](https://supabase.com/pricing)
- [Database backups](https://supabase.com/docs/guides/platform/backups)
- [Production checklist](https://supabase.com/docs/guides/platform/going-into-prod)

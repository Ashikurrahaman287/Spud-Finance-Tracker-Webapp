# Production Launch Checklist

This is the ordered operator checklist for moving Finance Tracker toward production. Complete each step in order and keep a record of the project/environment names and results. **Never paste credentials, API keys, database passwords, access tokens, or Telegram tokens into this document, Git, chat, or logs.**

> **Current launch status: NOT independently verified for public financial use.** Bot pairing, signed transaction commands, and summaries are implemented, but the hosted migration, matching secrets, and production end-to-end flow must still be verified. A successful Vercel build or a green `/api/v1/health` response does not clear these blockers. The health endpoint only indicates that the web process answered.

## What “launch today” can mean

- **Public preview/demo:** You may deploy the current frontend to a Vercel Preview URL for evaluation, with clear notice that it is a demo and must not be used for real financial records. Do not invite users to enter sensitive data.
- **Public financial service:** Do not open it to the public until every mandatory gate in this checklist is complete. Supabase login by itself is not sufficient.
- **Telegram bot:** Pairing, signed commands, income/expense logging, debt/credit balances, and summaries require the corresponding migrations and server-only secrets. Debt/credit principal is kept out of income/expense totals. Bot user-account transfers and account creation are not implemented; hosted authorization and financial flows remain unverified.

## Phase A — Confirm the target and protect credentials

### 1. Decide and record the intended scope

- [ ] Choose one: public preview/demo, private test, or public financial service.
- [ ] Decide whether the launch is commercial. If it is, use a Vercel plan permitted for commercial use; Vercel Hobby is restricted to personal, non-commercial use.
- [ ] Keep Telegram out of scope for public financial use until its hosted security and workflows are verified.
- [ ] Decide which account onboarding flow the public web app will use.

**Current blocker:** website passwordless email OTP sign-up is implemented locally but has not been verified against a confirmed hosted Supabase project. The current website registration flow conflicts with `TASK/Task07`'s Telegram-only account-creation rule. Resolve that product policy, configure the confirmation email template, production SMTP, redirect allow-list, and onboarding, then test before inviting users.

### 2. Check local workspace and tests

From the repository root in PowerShell:

```powershell
git status --short
git branch --show-current
git log -5 --oneline
pnpm install --frozen-lockfile
pnpm lint
pnpm typecheck
pnpm build
```

- [ ] Resolve any test/build failure before proceeding.
- [ ] Review the exact code/commit intended for release.
- [ ] Confirm `.env`, `.env.local`, and `apps/bot/.env` are not tracked.
- [ ] Do not deploy unreviewed local edits; commit/push only the intended changes.

Known local result at checklist creation: lint, type-check, and production build pass. These checks do **not** exercise hosted Supabase Auth or public onboarding.

## Phase B — Configure development Supabase first

### 3. Confirm your Supabase CLI login and create a development project

Being logged in to the Supabase website or CLI does not create or link a project. First create a dedicated **development** project in the Supabase Dashboard. Choose the region deliberately. Do not use the production project for development or test data.

From PowerShell:

```powershell
pnpm exec supabase --version
pnpm exec supabase projects list
```

If `projects list` asks you to authenticate, log in interactively:

```powershell
pnpm exec supabase login
```

Do not pass an access token in the command line. Keep the project ref and database password in your password manager; do not put them in Git or this checklist.

- [ ] Development project exists.
- [ ] You can identify its exact project ref in the Dashboard.
- [ ] Development and production are, or will be, separate Supabase projects.

### 4. Link only the development project and inspect before migrating

Use the development project's actual ref:

```powershell
pnpm exec supabase link --project-ref <development-project-ref>
pnpm exec supabase projects list
pnpm exec supabase migration list --remote
```

Before any push, independently confirm in the Supabase Dashboard that the linked project ref is the development project. Review its current schema and migration history. Do not assume it is empty.

The repository currently has nineteen numbered migrations under `supabase/migrations/`, from `20261201000100` through `20261211000800`. Review all of them and check the remote PostgreSQL version before applying.

Preview the pending migration operation:

```powershell
pnpm exec supabase db push --dry-run
```

- [ ] Dry-run output contains only the migrations you expect.
- [ ] No destructive reset or unexpected schema change is proposed.
- [ ] The database version and migration order are compatible.

If anything is unexpected, **stop**. Do not use `supabase db reset` against a remote project. Do not force migration history or delete tables to make the command pass.

After review, apply migrations to the confirmed **development** project:

```powershell
pnpm exec supabase db push
pnpm exec supabase migration list --remote
```

- [ ] All intended migrations show as applied to development.
- [ ] Record the migration versions and the development project ref in a private operational record (not in this file if it is public).
- [ ] Run the local SQL integrity and RLS tests against disposable/local data; verify the hosted development schema and grants separately.

### 5. Configure and verify development Auth

In the development Supabase Dashboard:

1. Set Site URL to `http://localhost:3000` while doing local testing.
2. Add the exact local callback URL `http://localhost:3000/auth/callback`.
3. Configure email confirmation, password recovery, and a working email sender appropriate for testing.
4. Configure production Site URL and callback only on the separate production Supabase project when it exists.

In `apps/web/.env.local` (ignored by Git), set only the development values:

```dotenv
NEXT_PUBLIC_SUPABASE_URL=https://<development-project-ref>.supabase.co
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sb_publishable_<development-project-key>
```

Never use a Supabase secret/service-role key as a browser variable. Do not add a secret key just because it appears in an example template; the current web app does not require one.

Run the app and verify with a dedicated test identity:

```powershell
pnpm dev
```

- [ ] Login succeeds for an existing, intentionally provisioned test account.
- [ ] Email confirmation and callback behave as configured.
- [ ] Recovery email and password reset work end to end.
- [ ] Anonymous requests cannot view private pages/data.
- [ ] Two test users cannot access each other's profile, workspace, accounts, or transactions.
- [ ] Financial writes use the authorized RPCs and preserve ledger integrity/idempotency.

**Stop if you cannot create and verify a test user through `/register`.** Do not manually weaken RLS, expose a service key, or invent an unreviewed SQL user-creation path.

## Phase C — Close product and security blockers

### 6. Implement and test public onboarding

Before inviting public users, verify the implemented email/OTP onboarding flow end to end. It requires migration `20261201001100_email_signup_profiles.sql`; it must create users through Supabase Auth, establish only the verified authenticated user's profile/workspace state, and never permit browser clients to provision arbitrary users.

- [ ] Product owner approves the intended account-creation and identity policy.
- [ ] The implementation uses least privilege and preserves RLS.
- [ ] Test confirmation, duplicate/idempotent requests, rejected/expired links, and abuse/rate-limit behavior.
- [ ] Test the complete first-user path from `/register` through email OTP, sign-in, and a private workspace.

If onboarding is not complete, public financial service launch remains **NO-GO**.

### 7. Complete the production security and financial test gate

- [ ] Review the current RLS policies and function grants in the exact migration state intended for release.
- [ ] Test anonymous access and cross-user/workspace isolation.
- [ ] Test account creation, opening balances, income, expenses, transfers, reversals, duplicate idempotency keys, currency validation, and ledger reconciliation.
- [ ] Test malformed input, unauthorized API calls, session refresh/expiry, recovery, and rate limiting.
- [ ] Ensure API errors and logs do not reveal tokens, passwords, private descriptions, or unnecessary personal data.
- [ ] Remove or disable test-only users, bypasses, and debug behavior using supported application flows.
- [ ] Run a dependency/security review and investigate all high/critical findings.

### 8. Decide whether admin features are in scope

Admin login and RBAC are not implemented. Either:

- explicitly exclude admin/support functionality from launch and verify no unprotected admin surface exists; or
- implement least-privilege admin roles, bootstrap, audit, and access tests before exposing it.

Do not grant administrative access based on editable profile metadata or client-supplied role values.

### 9. Configure and verify the Telegram bot

The bot has signed pairing, transaction, and summary routes, but they require migration `20261201001000`, matching server-only secrets, and end-to-end testing against the deployed project. Bot transfers, account creation, and true debt/loan balances remain unsupported.

- [ ] Configure `SUPABASE_SECRET_KEY` and `BOT_INTERNAL_API_SECRET` as server-only Vercel variables; the latter must match the bot's local Docker environment.
- [ ] Apply and verify migration `20261201001000` in the same Supabase project used by Vercel.
- [ ] Use a separate test bot token first; generate a pairing code from signed-in Settings and test `/link`, `/Debt`, `/Income`, `/Today`, `/L7`, and `/L30` in private chat.
- [ ] Do not invite public users until hosted authorization, idempotency, logging, and financial results have been verified.
- [ ] Do not mistake Docker's restart policy for availability: a sleeping/offline laptop takes the bot offline.

## Phase D — Provision production separately

### 10. Create a separate production Supabase project

Only after Phases B and C pass:

- [ ] Create a new production Supabase project; never repurpose the development project.
- [ ] Select the region and plan based on user location, privacy obligations, availability, backup, and recovery requirements.
- [ ] Configure production Auth Site URL, exact callback allow-list, email sender, and security settings.
- [ ] Record the production project ref securely. Do not copy development records to production.
- [ ] Configure actual backup/PITR capabilities and costs for the selected plan; test restore in a separate environment.

### 11. Review and apply production migrations safely

Before linking production:

- [ ] Review the migration diff, development test evidence, and exact migration versions.
- [ ] Confirm production project ref from the Dashboard with a second deliberate check.
- [ ] Determine whether the project contains any schema/data or migration history already.
- [ ] Arrange a backup/export and know how to restore it before modifying a populated production database.

Then link and inspect:

```powershell
pnpm exec supabase link --project-ref <production-project-ref>
pnpm exec supabase migration list --remote
pnpm exec supabase db push --dry-run
```

If the target, history, or dry-run output is not exactly expected, stop. After the approved dry run, apply only pending reviewed migrations:

```powershell
pnpm exec supabase db push
pnpm exec supabase migration list --remote
```

- [ ] Verify schema, functions, grants, RLS, and migration versions in production.
- [ ] Do not use `db reset --remote`, rewrite applied migration history, or delete financial data to solve a deployment issue.
- [ ] For an incorrect/failed migration, stop writes if necessary, preserve logs/backups, and plan a reviewed forward fix.

## Phase E — Deploy the frontend to Vercel

### 12. Create a Vercel project and deploy a Preview

1. Connect the intended GitHub repository.
2. Set **Root Directory** to `apps/web`.
3. Enable **Include source files outside of the Root Directory in the Build Step**, because the web app imports `packages/contracts`.
4. Select the Next.js preset and use Node.js `24.x`.
5. Keep Vercel's detected build/output settings; do not configure a static export.
6. Confirm Vercel uses the repository-root `pnpm-lock.yaml` and the workspace install.
7. Deploy a Preview first. Do not assign the production domain yet.

In Vercel Preview environment variables, set the **development** Supabase URL and publishable key only. Keep Production variables unset until production project checks pass.

- [ ] Preview deployment builds successfully.
- [ ] Preview variables point to development, never production.
- [ ] Sign-in/callback, protected pages, API authorization, and error logs are tested on Preview.
- [ ] Confirm preview use is appropriate for the Vercel plan and intended audience.

### 13. Configure Vercel Production environment

In Vercel **Project → Settings → Environment Variables**, set the Production environment only:

```text
NEXT_PUBLIC_SUPABASE_URL=<production Supabase project URL>
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=<production publishable key>
```

The public app configuration values are the Supabase URL and publishable key. The signed Telegram API also requires `SUPABASE_SECRET_KEY` and `BOT_INTERNAL_API_SECRET` as **server-only Vercel Production variables**. The bot's secret must match the value in its private `.env`; keep the Telegram token only in the bot container. Never expose secrets in a `NEXT_PUBLIC_` variable.

- [ ] Preview and Production values have been checked against their respective project refs.
- [ ] No private credentials are in Git or browser bundles.
- [ ] Production build/deployment uses the intended commit SHA.

### 14. Configure the domain and HTTPS

1. Add the approved domain in Vercel.
2. Add only the DNS records Vercel requests; preserve unrelated records.
3. Wait for Vercel to confirm domain ownership and HTTPS certificate status.
4. Set the Production Supabase Site URL to the canonical `https://` origin.
5. Add the exact production callback `https://<domain>/auth/callback` to the Supabase redirect allow-list.
6. Verify cookie/session flow and redirects on the real HTTPS domain.

- [ ] Root and `www` behavior is intentional and redirects to one canonical origin.
- [ ] HTTPS works without certificate warnings.
- [ ] Auth never redirects to an unapproved host.

## Phase F — Final smoke checks and release decision

### 15. Run public-safe smoke tests

Use a dedicated test identity and clearly marked test data. Never use a real user's financial records for smoke tests.

- [ ] Home page and static assets load.
- [ ] `/api/v1/health` returns success (web process only; not a database health proof).
- [ ] Login, Auth callback, session refresh, protected routes, logout, and recovery pass.
- [ ] Anonymous and cross-user requests are denied.
- [ ] Account, income, expense, transfer, balance, history, and report checks pass if these features are included in scope.
- [ ] Logs do not contain secrets or private financial details.
- [ ] Monitoring/alerts are configured for website errors and Supabase availability.
- [ ] Backup and restore have been tested away from production.
- [ ] A Vercel rollback target and database forward-fix owner are known.

### 16. Make the launch decision

Mark **GO for public financial use** only if every required check above is complete, onboarding works for a new public user, authorization/RLS and financial tests pass, production recovery is understood, and the owner explicitly approves release.

If any prerequisite is unresolved:

- leave the app in Preview/private testing or label it clearly as a non-financial demo;
- do not invite the public to enter real financial or personal data;
- do not claim the Telegram bot or admin operations are available;
- record the blocker and owner for the next action.

## Current known blockers

As of this checklist:

1. No hosted development/production Supabase project has been verified in this workspace.
2. Website registration exists but hosted email OTP, production email delivery, and new-user onboarding have not been verified.
3. Bot commands require migration `20261201001000`, matching production secrets, and end-to-end testing against the deployed project.
4. Admin RBAC is not implemented.
5. Hosted Auth, registration, restore, monitoring, and end-to-end production checks remain unverified.

Therefore current status is **NO-GO for public financial use**. A Supabase login is progress, not evidence that these launch requirements are satisfied.

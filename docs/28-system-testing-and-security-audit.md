# System Testing and Security Audit

## Validation Performed

- Supabase local migrations replay successfully on PostgreSQL 17.
- Financial integrity SQL suite passes directly with `ON_ERROR_STOP=1`.
- RLS security SQL suite passes directly with synthetic Auth identities.
- Web lint, typecheck, and production build pass.
- Bot Python sources compile.
- Bot Docker image builds successfully as UID 10001.
- Git secret scan found only tracked `.env.example` templates; no private `.env` or key/token file was tracked.

## Security Findings

- RLS and direct privileges protect private financial tables and ledger writes.
- Public registration is absent.
- Account provisioning remains service-role-only and Telegram-controlled.
- Dashboard, account, transaction, transfer, report, and settings operations derive identity from verified sessions.
- The bot has no direct Supabase access.

## Remaining Risks

- Hosted Supabase project is not linked; live Auth and RLS sessions are untested.
- Internal bot HMAC signing and replay protection are not implemented.
- Bot income/expense/transfer flows are not implemented.
- Live admin RBAC and admin routes are not implemented.
- Multi-currency conversion is intentionally unsupported.
- Python pytest host environment is missing dev dependencies; Docker build validation is available.

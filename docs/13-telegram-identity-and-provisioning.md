# Telegram Identity and Provisioning

## Account Creation Boundary

Users may create accounts through the website with passwordless Supabase email OTP sign-up. Telegram identity remains a separate, optional association that users link from an authenticated web session. Telegram usernames are never authentication factors. This current behavior conflicts with `TASK/Task07`'s Telegram-only account-creation requirement and must be reconciled before public launch.

The immutable external identity is the positive `telegram_user_id` `BIGINT`. `telegram_username`, first name, and last name are mutable display metadata. A Telegram identity is unique across the `telegram_accounts` table and active association is enforced in provisioning and pairing operations.

## Trusted Provisioning

`provision_telegram_identity` is service-role-only and accepts a pre-created trusted Supabase Auth UUID plus Telegram update/identity data. It validates:

- The Auth email alias for the numeric Telegram ID.
- Supabase App Metadata identity provider and Telegram ID.
- Telegram update uniqueness and status.
- Existing identity conflicts.

The bot update table prevents repeated update processing. Profile and Telegram association rows are committed in the database operation, while the full Supabase Auth cross-service lifecycle remains reconciliable through the returned/recorded update state.

## Pairing Lifecycle

Authenticated existing users may call `issue_telegram_pairing_token` to invalidate prior active pairings and issue a new 10-minute token. The database stores only a SHA-256-style 64-character token digest, never the raw pairing token.

`consume_telegram_pairing` is service-role-only. It verifies the digest, expiry, one-time consumption, numeric Telegram ID, and cross-user conflicts before atomically consuming the pairing and updating the Telegram association.

No browser or public API may submit arbitrary Telegram ID ownership. Pairing cannot create a Supabase account; it links an already provisioned authenticated identity.

## Credentials and Recovery

Supabase Auth owns passwords and sessions. Passwords are not derived from Telegram IDs or usernames, and no plaintext or hashed password is stored by application tables. Website sign-up verifies email using a Supabase OTP, then creates the user's own profile through RLS and sends them to workspace onboarding. The profile does not automatically gain a Telegram association; account linking remains an explicit one-time code flow. Password recovery uses Supabase email recovery.

## Bot-to-Backend Security

The future Next.js bot API must authenticate server-to-server using the internal API secret and timestamped request signatures, enforce replay windows and idempotency keys, and never expose the Supabase secret or internal API secret in browser code. The database already exposes narrowly scoped service-role functions; routine web operations do not use service-role credentials.

## Database and Audit Security

`telegram_pairing_tokens` is RLS-enabled and has no table grants to `PUBLIC`, `anon`, or `authenticated`. Pairing issuance is an authenticated RPC; token consumption is service-role-only. Telegram account mutation remains restricted. Account provisioning, pairing issuance/consumption, and rejected conflicts are recorded in redacted activity logs without credentials or raw pairing values.

## Remaining Manual Work

- Generate and rotate the internal bot API secret outside Git.
- Implement the bot HTTP caller and timestamp/signature replay rules.
- Configure production email OTP templates, SMTP, and hosted callback URLs.
- Test account creation, email confirmation, workspace onboarding, sign-in, and Telegram linking end to end.

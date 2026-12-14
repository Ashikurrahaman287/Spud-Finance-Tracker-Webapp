# Telegram Identity and Provisioning

## Account Creation Boundary

Users authenticate through passwordless Supabase email OTP on the website or in the Telegram bot. Both interfaces resolve to the same Supabase Auth UUID for a given email; Telegram login automatically associates the Telegram identity with that UUID. Telegram usernames are never authentication factors.

The immutable external identity is the positive `telegram_user_id` `BIGINT`. `telegram_username`, first name, and last name are mutable display metadata. A Telegram identity is unique across the `telegram_accounts` table and active association is enforced in provisioning and pairing operations.

## Trusted Provisioning

`provision_telegram_identity` is service-role-only and accepts a pre-created trusted Supabase Auth UUID plus Telegram update/identity data. It validates:

- The Auth email alias for the numeric Telegram ID.
- Supabase App Metadata identity provider and Telegram ID.
- Telegram update uniqueness and status.
- Existing identity conflicts.

The bot update table prevents repeated update processing. Profile and Telegram association rows are committed in the database operation, while the full Supabase Auth cross-service lifecycle remains reconciliable through the returned/recorded update state.

## Pairing Lifecycle

After OTP verification, the bot requests an internal one-use token for the verified Supabase Auth identity. The token expires in 10 minutes, is never displayed to or entered by the user, and only its SHA-256-style 64-character digest is stored.

`consume_telegram_pairing` is service-role-only. It verifies the digest, expiry, one-time consumption, numeric Telegram ID, and cross-user conflicts before atomically consuming the pairing and updating the Telegram association.

No browser or public API may submit arbitrary Telegram ID ownership. The pairing operation does not create an Auth identity; it binds the Telegram ID to the identity established by Supabase OTP. Existing same-user associations are idempotent, while cross-user conflicts fail closed.

## Credentials and Recovery

Supabase Auth owns the user identity and sessions. Telegram IDs and usernames are never used to generate credentials. Email OTP verification initializes the profile under the same Auth UUID used by the webapp; Telegram association is automatic after successful verification. The pairing token remains an internal backend capability, not a credential users share.

## Bot-to-Backend Security

The future Next.js bot API must authenticate server-to-server using the internal API secret and timestamped request signatures, enforce replay windows and idempotency keys, and never expose the Supabase secret or internal API secret in browser code. The database already exposes narrowly scoped service-role functions; routine web operations do not use service-role credentials.

## Database and Audit Security

`telegram_pairing_tokens` is RLS-enabled and has no table grants to `PUBLIC`, `anon`, or `authenticated`. Pairing issuance is an authenticated RPC; token consumption is service-role-only. Telegram account mutation remains restricted. Account provisioning, pairing issuance/consumption, and rejected conflicts are recorded in redacted activity logs without credentials or raw pairing values.

## Remaining Manual Work

- Generate and rotate the internal bot API secret outside Git.
- Implement the bot HTTP caller and timestamp/signature replay rules.
- Configure production email OTP templates, SMTP, and hosted callback URLs.
- Test account creation, email confirmation, workspace onboarding, sign-in, and Telegram linking end to end.

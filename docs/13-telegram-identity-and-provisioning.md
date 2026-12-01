# Telegram Identity and Provisioning

## Account Creation Boundary

All accounts remain Telegram-only. There is no public web, email, Google, or arbitrary bot username account creation channel.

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

Supabase Auth owns passwords and sessions. Passwords are not derived from Telegram IDs or usernames, and no plaintext or hashed password is stored by application tables. Telegram-issued users receive randomly generated Auth credentials outside this repository's public web flow. Website login remains through the official Supabase email/password client only once a credential is intentionally provisioned; recovery can be issued through the Telegram-controlled bot recovery update and a short-lived Supabase recovery link.

## Bot-to-Backend Security

The future Next.js bot API must authenticate server-to-server using the internal API secret and timestamped request signatures, enforce replay windows and idempotency keys, and never expose the Supabase secret or internal API secret in browser code. The database already exposes narrowly scoped service-role functions; routine web operations do not use service-role credentials.

## Database and Audit Security

`telegram_pairing_tokens` is RLS-enabled and has no table grants to `PUBLIC`, `anon`, or `authenticated`. Pairing issuance is an authenticated RPC; token consumption is service-role-only. Telegram account mutation remains restricted. Account provisioning, pairing issuance/consumption, and rejected conflicts are recorded in redacted activity logs without credentials or raw pairing values.

## Remaining Manual Work

- Generate and rotate the internal bot API secret outside Git.
- Implement the bot HTTP caller and timestamp/signature replay rules.
- Implement Supabase Auth administrative credential issuance in a trusted server environment.
- Configure a separate bot service URL and hosted development callback URLs.

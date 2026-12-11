# Telegram Onboarding and Account Integration

## Status

This task establishes the safe Telegram command boundary only. `/start`, `/help`, `/settings`, and `/link` are available in the bot, but no bot command can create accounts, issue credentials, link identities, or access financial data.

## Identity and Provisioning Model

The database uses immutable positive Telegram numeric IDs. The website supports passwordless Supabase email OTP registration; Telegram linking remains optional and requires a user-authenticated, one-time pairing code. Provisioning RPCs validate a pre-provisioned Supabase Auth UUID and Telegram update; they are service-role-only and cannot be called by browser users or public routes. Existing identity lookup is service-role-only. This account-creation policy conflicts with `TASK/Task07`'s Telegram-only rule and remains an owner decision.

## Pairing and Linking

Website users can call the authenticated pairing-token issuance RPC. A pairing token is hashed, expires in 10 minutes, is single-use, and can only be consumed by the service-role pairing function after Telegram identity verification. Arbitrary Telegram IDs or account IDs cannot be submitted as proof of website ownership.

## Credential Decision

No permanent plaintext password or predictable Telegram-derived credential is created in this implementation. The required first-time credential-establishment decision remains unresolved: it needs an approved short-lived, single-use setup-link design and trusted Supabase Auth administrative issuance/recovery implementation. The bot therefore does not send credentials or setup links.

## Bot Commands

- `/start`: explains provisioning setup and does not create an account.
- `/help`: lists safe foundation commands.
- `/settings`: directs users to web settings after existing-account linking.
- `/link`: instructs signed-in website users to initiate pairing securely.

## Security Boundaries

The bot has no Supabase service-role key or direct database access. Internal backend signing and replay enforcement are implemented for the current bot operations. Production email OTP delivery and hosted account registration still require configuration and end-to-end verification.

## Verification

Bot Python sources compile and the web production build passes. Live Supabase provisioning, Telegram pairing, language state, and hosted credential issuance remain pending approved credentials and internal API signing.

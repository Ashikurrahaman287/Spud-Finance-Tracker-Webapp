# Telegram Onboarding and Account Integration

## Current Flow

The webapp and Python bot authenticate with Supabase email OTP. A user who verifies the same email in both interfaces resolves to the same Supabase Auth UUID; Telegram login then associates the Telegram numeric ID with that existing Auth identity. Financial accounts and transactions remain in Supabase and are authorized through the same user/workspace mapping.

The bot exposes `/login`, not a separate user-operated linking command. After OTP verification, it uses an internal short-lived, single-use pairing token to bind the verified Auth UUID to Telegram's numeric user ID. The token is not displayed to users or entered into chat. Repeated login uses the existing association, and uniqueness constraints reject attempts to attach an already-associated Telegram ID to another Supabase user. Existing associations are not deleted or rewritten by login.

## Identity and Provisioning Model

Supabase Auth is the sole user identity authority. Email OTP through either interface returns the existing user for that email; profile initialization is keyed by the Auth UUID rather than by a Telegram-derived or synthetic identity. Telegram account associations use immutable positive numeric IDs, and the database enforces uniqueness. The bot has no Supabase service-role key or direct database connection.

## Bot Commands

- `/start`: introduces the bot and directs unauthenticated users to `/login`.
- `/login`: verifies an email OTP and automatically associates the Telegram identity.
- `/help`: lists available commands.
- `/settings`: directs users to web settings and explains same-email login.
- Finance commands use the linked user's existing Supabase accounts and records.

## Security Boundaries

The bot reaches financial APIs through the HMAC-authenticated backend gateway. Supabase pairing tokens are internal, hashed at rest, short-lived, single-use, and bound by the pairing RPC to the authenticated user and Telegram numeric ID. Identity conflicts fail closed with a clear error; they do not reveal another user's financial data. Existing account associations and database uniqueness protections are retained.

## Verification

Automated tests cover OTP identity propagation, pairing conflicts and retries, financial authorization, and transaction persistence. Production OTP delivery, deployment configuration, and live Telegram behavior remain environment-dependent and must be verified separately.

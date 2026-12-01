# Telegram Income and Expense Entry

## Status

Not implemented. This task is blocked by missing prerequisites:

- A signed and replay-protected internal bot API, as specified in Tasks08/09.
- A backend route that resolves verified Telegram numeric IDs to profile/workspace/account/category authorization.
- The approved Telegram account credential/onboarding lifecycle from Task18.
- A bot-side API contract for account/category reads and income/expense confirmation.

## Required Architecture

The final flow must be Telegram update → aiogram → authenticated internal API → existing `post_income_expense` RPC → shared transactions/ledger tables. The bot must never use Supabase service-role credentials or submit user/workspace IDs derived from chat input.

## Required Safety Behavior

Every draft must expire, remain user-scoped, and require explicit confirm/cancel. Confirmation uses an idempotency key and backend Telegram update deduplication. Account and category ownership are revalidated before posting. A timeout never produces a blind retry.

## Amount Rules

The bot will validate positive integer minor units, account currency precision, active account status, category type, transaction date, and ISO timezone. Python must not use float monetary arithmetic.

## Not Implemented

No `/income` or `/expense` handlers, pending FSM, direct database access, or natural-language parser were added in this foundation task. This prevents a separate or bypassing ledger implementation.
